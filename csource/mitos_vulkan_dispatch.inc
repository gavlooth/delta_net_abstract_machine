/* Included by mitos_vulkan_bridge.c to reuse loader enumeration and diagnostics. */
#include "mitos_vulkan_layout.h"
int mitos_vulkan_net_reduce(uint32_t *words,size_t count,const uint32_t *spirv,size_t spirv_bytes,
 const MitosVulkanRunConfig *config,char *diagnostic,size_t capacity) {
 int status=mitos_vulkan_net_validate(words,count,diagnostic,capacity);
 if(status) return status;
 if(!config || !spirv || spirv_bytes<20 || spirv_bytes%4 || spirv[0]!=0x07230203u
  || !config->steps_per_dispatch || !config->max_dispatches || !config->max_steps
  || config->max_steps>UINT32_MAX-words[H_STEPS]
  || config->max_dispatches>UINT32_MAX-words[H_DISPATCHES])
  return mitos_vulkan_error(diagnostic,capacity,MITOS_VULKAN_INVALID_ARGUMENT,"invalid Vulkan shader, limits, or exhausted counters");
#if !defined(__linux__)
 return mitos_vulkan_error(diagnostic,capacity,MITOS_VULKAN_UNSUPPORTED_PLATFORM,"Vulkan execution requires Linux loader support");
#else
 MitosVulkanCapabilities caps;
 status=mitos_vulkan_probe(config->device_index,&caps,diagnostic,capacity);if(status) return status;
 if(caps.effective_api_version<VK_API_VERSION_1_2 || !caps.shader_int64
  || count>caps.max_storage_buffer_range/4 || caps.max_push_constants_size<4
  || !caps.max_descriptor_set_storage_buffers || !caps.max_per_stage_descriptor_storage_buffers)
  return mitos_vulkan_error(diagnostic,capacity,MITOS_VULKAN_INVALID_ARGUMENT,"indexed shader requires Vulkan 1.2, shaderInt64 and a fitting storage buffer");
 void *loader=dlopen("libvulkan.so.1",RTLD_NOW|RTLD_LOCAL);
 if(!loader) return mitos_vulkan_error(diagnostic,capacity,MITOS_VULKAN_LOADER_ERROR,"cannot load libvulkan.so.1");
 VkInstance instance=VK_NULL_HANDLE;VkDevice device=VK_NULL_HANDLE;
 VkBuffer buffer=VK_NULL_HANDLE;VkDeviceMemory memory=VK_NULL_HANDLE;
 VkShaderModule shader=VK_NULL_HANDLE;VkDescriptorSetLayout descriptor_layout=VK_NULL_HANDLE;
 VkPipelineLayout pipeline_layout=VK_NULL_HANDLE;VkPipeline pipeline=VK_NULL_HANDLE;
 VkDescriptorPool descriptor_pool=VK_NULL_HANDLE;VkCommandPool command_pool=VK_NULL_HANDLE;
 VkFence fence=VK_NULL_HANDLE;void *mapped=NULL;VkPhysicalDevice *devices=NULL;
 VkResult result=VK_SUCCESS;
 /* Resolve loader trampolines as a complete set before allocating Vulkan objects,
  * so every partial-construction failure has its matching destruction function. */
#define MV_FUNCTIONS(X) \
 X(vkCreateInstance) X(vkDestroyInstance) X(vkEnumeratePhysicalDevices) \
 X(vkGetPhysicalDeviceProperties) X(vkGetPhysicalDeviceFeatures) \
 X(vkGetPhysicalDeviceMemoryProperties) X(vkGetPhysicalDeviceQueueFamilyProperties) \
 X(vkCreateDevice) X(vkDestroyDevice) X(vkGetDeviceQueue) X(vkDeviceWaitIdle) \
 X(vkCreateBuffer) X(vkDestroyBuffer) X(vkGetBufferMemoryRequirements) \
 X(vkAllocateMemory) X(vkFreeMemory) X(vkBindBufferMemory) X(vkMapMemory) X(vkUnmapMemory) \
 X(vkFlushMappedMemoryRanges) X(vkInvalidateMappedMemoryRanges) \
 X(vkCreateShaderModule) X(vkDestroyShaderModule) \
 X(vkCreateDescriptorSetLayout) X(vkDestroyDescriptorSetLayout) \
 X(vkCreatePipelineLayout) X(vkDestroyPipelineLayout) X(vkCreateComputePipelines) X(vkDestroyPipeline) \
 X(vkCreateDescriptorPool) X(vkDestroyDescriptorPool) X(vkAllocateDescriptorSets) X(vkUpdateDescriptorSets) \
 X(vkCreateCommandPool) X(vkDestroyCommandPool) X(vkAllocateCommandBuffers) X(vkResetCommandBuffer) \
 X(vkBeginCommandBuffer) X(vkEndCommandBuffer) X(vkCmdPipelineBarrier) X(vkCmdBindPipeline) \
 X(vkCmdBindDescriptorSets) X(vkCmdPushConstants) X(vkCmdDispatch) \
 X(vkCreateFence) X(vkDestroyFence) X(vkResetFences) X(vkWaitForFences) X(vkQueueSubmit)
#define MV_DECLARE(name) PFN_##name name=(PFN_##name)dlsym(loader,#name);
 MV_FUNCTIONS(MV_DECLARE)
#undef MV_DECLARE
#define MV_REQUIRE(name) if(!name) {status=mitos_vulkan_error(diagnostic,capacity,MITOS_VULKAN_LOADER_ERROR,"missing Vulkan trampoline %s",#name);goto done;}
 MV_FUNCTIONS(MV_REQUIRE)
#undef MV_REQUIRE
#define MV_CHECK(call) do {result=(call);if(result!=VK_SUCCESS) {status=mitos_vulkan_error(diagnostic,capacity, \
 result==VK_ERROR_OUT_OF_HOST_MEMORY||result==VK_ERROR_OUT_OF_DEVICE_MEMORY?MITOS_VULKAN_OUT_OF_MEMORY:MITOS_VULKAN_API_ERROR, \
 "%s failed (VkResult %d); caller graph not imported",#call,(int)result);goto done;}} while(0)
 VkApplicationInfo app={.sType=VK_STRUCTURE_TYPE_APPLICATION_INFO,.pApplicationName="Mitos indexed net reducer",.apiVersion=VK_API_VERSION_1_2};
 VkInstanceCreateInfo ici={.sType=VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO,.pApplicationInfo=&app};
 MV_CHECK(vkCreateInstance(&ici,NULL,&instance));
 uint32_t device_count=0;MV_CHECK(mitos_vulkan_devices(vkEnumeratePhysicalDevices,instance,&devices,&device_count));
 if(caps.device_index>=device_count) {status=mitos_vulkan_error(diagnostic,capacity,MITOS_VULKAN_NO_DEVICE,"device enumeration changed after probe");goto done;}
 VkPhysicalDevice physical=devices[caps.device_index];VkPhysicalDeviceProperties properties;
 vkGetPhysicalDeviceProperties(physical,&properties);
 uint32_t family;VkQueueFamilyProperties qp;
 status=mitos_vulkan_compute_queue(vkGetPhysicalDeviceQueueFamilyProperties,physical,&family,&qp);if(status) goto done;
 VkPhysicalDeviceFeatures features;vkGetPhysicalDeviceFeatures(physical,&features);
 if(properties.vendorID!=caps.vendor_id || properties.deviceID!=caps.device_id
  || strcmp(properties.deviceName,caps.device_name) || properties.apiVersion<VK_API_VERSION_1_2
  || !features.shaderInt64 || family==UINT32_MAX || count>properties.limits.maxStorageBufferRange/4) {
  status=mitos_vulkan_error(diagnostic,capacity,MITOS_VULKAN_NO_DEVICE,"device identity/features changed after capability probe");goto done;
 }
 float priority=1;VkDeviceQueueCreateInfo qci={.sType=VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO,.queueFamilyIndex=family,.queueCount=1,.pQueuePriorities=&priority};
 VkPhysicalDeviceFeatures enable={.shaderInt64=VK_TRUE};
 VkDeviceCreateInfo dci={.sType=VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO,.queueCreateInfoCount=1,.pQueueCreateInfos=&qci,.pEnabledFeatures=&enable};
 MV_CHECK(vkCreateDevice(physical,&dci,NULL,&device));VkQueue queue;vkGetDeviceQueue(device,family,0,&queue);
 VkBufferCreateInfo bci={.sType=VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO,.size=count*4,.usage=VK_BUFFER_USAGE_STORAGE_BUFFER_BIT,.sharingMode=VK_SHARING_MODE_EXCLUSIVE};
 MV_CHECK(vkCreateBuffer(device,&bci,NULL,&buffer));VkMemoryRequirements requirements;vkGetBufferMemoryRequirements(device,buffer,&requirements);
 VkPhysicalDeviceMemoryProperties mp;vkGetPhysicalDeviceMemoryProperties(physical,&mp);
 uint32_t memory_type=UINT32_MAX;bool coherent=false;
 for(uint32_t i=0;i<mp.memoryTypeCount;i++) if((requirements.memoryTypeBits&(1u<<i)) && (mp.memoryTypes[i].propertyFlags&VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT)) {
  bool candidate=(mp.memoryTypes[i].propertyFlags&VK_MEMORY_PROPERTY_HOST_COHERENT_BIT)!=0;
  if(memory_type==UINT32_MAX || candidate) {memory_type=i;coherent=candidate;if(candidate) break;}
 }
 if(memory_type==UINT32_MAX) {status=mitos_vulkan_error(diagnostic,capacity,MITOS_VULKAN_OUT_OF_MEMORY,"no host-visible storage buffer memory type");goto done;}
 VkMemoryAllocateInfo mai={.sType=VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,.allocationSize=requirements.size,.memoryTypeIndex=memory_type};
 MV_CHECK(vkAllocateMemory(device,&mai,NULL,&memory));MV_CHECK(vkBindBufferMemory(device,buffer,memory,0));
 MV_CHECK(vkMapMemory(device,memory,0,VK_WHOLE_SIZE,0,&mapped));memcpy(mapped,words,count*4);
 VkMappedMemoryRange range={.sType=VK_STRUCTURE_TYPE_MAPPED_MEMORY_RANGE,.memory=memory,.offset=0,.size=VK_WHOLE_SIZE};
 if(!coherent) MV_CHECK(vkFlushMappedMemoryRanges(device,1,&range));
 VkShaderModuleCreateInfo sci={.sType=VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO,.codeSize=spirv_bytes,.pCode=spirv};
 MV_CHECK(vkCreateShaderModule(device,&sci,NULL,&shader));
 VkDescriptorSetLayoutBinding binding={.binding=0,.descriptorType=VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,.descriptorCount=1,.stageFlags=VK_SHADER_STAGE_COMPUTE_BIT};
 VkDescriptorSetLayoutCreateInfo slci={.sType=VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO,.bindingCount=1,.pBindings=&binding};
 MV_CHECK(vkCreateDescriptorSetLayout(device,&slci,NULL,&descriptor_layout));
 VkPushConstantRange push={.stageFlags=VK_SHADER_STAGE_COMPUTE_BIT,.offset=0,.size=4};
 VkPipelineLayoutCreateInfo plci={.sType=VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO,.setLayoutCount=1,.pSetLayouts=&descriptor_layout,.pushConstantRangeCount=1,.pPushConstantRanges=&push};
 MV_CHECK(vkCreatePipelineLayout(device,&plci,NULL,&pipeline_layout));
 VkComputePipelineCreateInfo pci={.sType=VK_STRUCTURE_TYPE_COMPUTE_PIPELINE_CREATE_INFO,.stage={.sType=VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO,.stage=VK_SHADER_STAGE_COMPUTE_BIT,.module=shader,.pName="main"},.layout=pipeline_layout};
 MV_CHECK(vkCreateComputePipelines(device,VK_NULL_HANDLE,1,&pci,NULL,&pipeline));
 VkDescriptorPoolSize pool_size={.type=VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,.descriptorCount=1};
 VkDescriptorPoolCreateInfo dpci={.sType=VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO,.maxSets=1,.poolSizeCount=1,.pPoolSizes=&pool_size};
 MV_CHECK(vkCreateDescriptorPool(device,&dpci,NULL,&descriptor_pool));
 VkDescriptorSetAllocateInfo dsai={.sType=VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO,.descriptorPool=descriptor_pool,.descriptorSetCount=1,.pSetLayouts=&descriptor_layout};
 VkDescriptorSet descriptor;MV_CHECK(vkAllocateDescriptorSets(device,&dsai,&descriptor));
 VkDescriptorBufferInfo dbi={.buffer=buffer,.offset=0,.range=count*4};
 VkWriteDescriptorSet write={.sType=VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET,.dstSet=descriptor,.dstBinding=0,.descriptorCount=1,.descriptorType=VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,.pBufferInfo=&dbi};
 vkUpdateDescriptorSets(device,1,&write,0,NULL);
 VkCommandPoolCreateInfo cpci={.sType=VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO,.flags=VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT,.queueFamilyIndex=family};
 MV_CHECK(vkCreateCommandPool(device,&cpci,NULL,&command_pool));
 VkCommandBufferAllocateInfo cbai={.sType=VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO,.commandPool=command_pool,.level=VK_COMMAND_BUFFER_LEVEL_PRIMARY,.commandBufferCount=1};
 VkCommandBuffer command;MV_CHECK(vkAllocateCommandBuffers(device,&cbai,&command));
 VkFenceCreateInfo fci={.sType=VK_STRUCTURE_TYPE_FENCE_CREATE_INFO};MV_CHECK(vkCreateFence(device,&fci,NULL,&fence));
 uint32_t initial_steps=words[H_STEPS];
 for(uint32_t dispatch=0;dispatch<config->max_dispatches;dispatch++) {
  uint32_t *d=mapped;
  if(config->cancel && config->cancel(config->cancel_context)) {d[H_CANCEL]=1;d[H_STATE]=MV_CANCELLED;break;}
  if(d[H_STATE]==MV_FAILED || d[H_STATE]==MV_CANCELLED || d[H_STATE]==MV_BOUNDARY || d[H_STATE]==MV_QUIESCENT) break;
  uint32_t remaining=config->max_steps-(d[H_STEPS]-initial_steps);if(!remaining) break;
  uint32_t steps=remaining<config->steps_per_dispatch?remaining:config->steps_per_dispatch;
  MV_CHECK(vkResetCommandBuffer(command,0));MV_CHECK(vkResetFences(device,1,&fence));
  VkCommandBufferBeginInfo begin={.sType=VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO,.flags=VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT};
  MV_CHECK(vkBeginCommandBuffer(command,&begin));
  VkMemoryBarrier before={.sType=VK_STRUCTURE_TYPE_MEMORY_BARRIER,.srcAccessMask=VK_ACCESS_HOST_WRITE_BIT,.dstAccessMask=VK_ACCESS_SHADER_READ_BIT|VK_ACCESS_SHADER_WRITE_BIT};
  vkCmdPipelineBarrier(command,VK_PIPELINE_STAGE_HOST_BIT,VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT,0,1,&before,0,NULL,0,NULL);
  vkCmdBindPipeline(command,VK_PIPELINE_BIND_POINT_COMPUTE,pipeline);
  vkCmdBindDescriptorSets(command,VK_PIPELINE_BIND_POINT_COMPUTE,pipeline_layout,0,1,&descriptor,0,NULL);
  vkCmdPushConstants(command,pipeline_layout,VK_SHADER_STAGE_COMPUTE_BIT,0,4,&steps);vkCmdDispatch(command,1,1,1);
  VkMemoryBarrier after={.sType=VK_STRUCTURE_TYPE_MEMORY_BARRIER,.srcAccessMask=VK_ACCESS_SHADER_WRITE_BIT,.dstAccessMask=VK_ACCESS_HOST_READ_BIT|VK_ACCESS_HOST_WRITE_BIT};
  vkCmdPipelineBarrier(command,VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT,VK_PIPELINE_STAGE_HOST_BIT,0,1,&after,0,NULL,0,NULL);
  MV_CHECK(vkEndCommandBuffer(command));
  VkSubmitInfo submit={.sType=VK_STRUCTURE_TYPE_SUBMIT_INFO,.commandBufferCount=1,.pCommandBuffers=&command};
  MV_CHECK(vkQueueSubmit(queue,1,&submit,fence));MV_CHECK(vkWaitForFences(device,1,&fence,VK_TRUE,UINT64_MAX));
  if(!coherent) MV_CHECK(vkInvalidateMappedMemoryRanges(device,1,&range));
 }
 status=mitos_vulkan_net_validate(mapped,count,diagnostic,capacity);
 if(!status) memcpy(words,mapped,count*4);
 done:
 /* A fence/submit failure may leave work pending; never free its storage early.
  * DEVICE_LOST makes the lease unusable, and caller words remain unimported. */
 if(device && vkDeviceWaitIdle) vkDeviceWaitIdle(device);
 if(fence) vkDestroyFence(device,fence,NULL);
 if(command_pool) vkDestroyCommandPool(device,command_pool,NULL);
 if(descriptor_pool) vkDestroyDescriptorPool(device,descriptor_pool,NULL);
 if(pipeline) vkDestroyPipeline(device,pipeline,NULL);
 if(pipeline_layout) vkDestroyPipelineLayout(device,pipeline_layout,NULL);
 if(descriptor_layout) vkDestroyDescriptorSetLayout(device,descriptor_layout,NULL);
 if(shader) vkDestroyShaderModule(device,shader,NULL);
 if(mapped) vkUnmapMemory(device,memory);
 if(buffer) vkDestroyBuffer(device,buffer,NULL);
 if(memory) vkFreeMemory(device,memory,NULL);
 if(device) vkDestroyDevice(device,NULL);
 free(devices);if(instance) vkDestroyInstance(instance,NULL);dlclose(loader);
#undef MV_CHECK
#undef MV_FUNCTIONS
 return status;
#endif
}
