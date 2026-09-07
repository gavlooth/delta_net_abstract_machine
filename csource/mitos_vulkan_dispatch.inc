/* Included by mitos_vulkan_bridge.c to reuse loader enumeration and diagnostics. */
#include "mitos_vulkan_layout.h"
#include "../shaders/delta_net_kernels.h"
size_t mitos_vulkan_net_scratch_bytes(void) {return MV_SCRATCH_WORDS*4u;}
#if defined(__linux__)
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
 X(vkCreateCommandPool) X(vkDestroyCommandPool) X(vkAllocateCommandBuffers) \
 X(vkBeginCommandBuffer) X(vkEndCommandBuffer) X(vkCmdPipelineBarrier) X(vkCmdBindPipeline) \
 X(vkCmdBindDescriptorSets) X(vkCmdDispatch) \
 X(vkCreateFence) X(vkDestroyFence) X(vkResetFences) X(vkWaitForFences) X(vkQueueSubmit)
struct MitosVulkanSession {
 void *loader;
 VkInstance instance;
 VkDevice device;
 VkPhysicalDevice physical;
 VkPhysicalDeviceProperties properties;
 VkQueue queue;
 uint32_t family;
 VkShaderModule shader;
 VkDescriptorSetLayout descriptor_layout;
 VkPipelineLayout pipeline_layout;
 VkPipeline pipeline;
 bool failed;
#define MV_MEMBER(name) PFN_##name name;
 MV_FUNCTIONS(MV_MEMBER)
#undef MV_MEMBER
};
/* Both callers supply a nonempty control field inside the mapped allocation.
 * Expand to whole cache atoms without extending past that allocation. */
static VkMappedMemoryRange mv_control_range(VkDeviceMemory memory,VkDeviceSize allocation,
 VkDeviceSize offset,VkDeviceSize size,VkDeviceSize atom) {
 VkDeviceSize begin=offset-offset%atom,end=offset+size,padding=(atom-end%atom)%atom;
 return (VkMappedMemoryRange){.sType=VK_STRUCTURE_TYPE_MAPPED_MEMORY_RANGE,.memory=memory,
  .offset=begin,.size=padding>allocation-end?VK_WHOLE_SIZE:end+padding-begin};
}
/* Graph leases are synchronous. A failed session is poisoned: neither a lost
 * device nor unimported work is retried. Its owner drains workers before deinit. */
static void mitos_vulkan_session_release(MitosVulkanSession *session) {
 if(session->device) {
  session->vkDeviceWaitIdle(session->device);
  if(session->pipeline) session->vkDestroyPipeline(session->device,session->pipeline,NULL);
  if(session->pipeline_layout) session->vkDestroyPipelineLayout(session->device,session->pipeline_layout,NULL);
  if(session->descriptor_layout) session->vkDestroyDescriptorSetLayout(session->device,session->descriptor_layout,NULL);
  if(session->shader) session->vkDestroyShaderModule(session->device,session->shader,NULL);
  session->vkDestroyDevice(session->device,NULL);
  session->device=VK_NULL_HANDLE;
 }
 if(session->instance) {
  session->vkDestroyInstance(session->instance,NULL);
  session->instance=VK_NULL_HANDLE;
 }
 if(session->loader) {dlclose(session->loader);session->loader=NULL;}
 session->failed=true;
}
#else
struct MitosVulkanSession {int unused;};
#endif

void mitos_vulkan_session_deinit(MitosVulkanSession **session) {
 if(!session || !*session) return;
#if defined(__linux__)
 mitos_vulkan_session_release(*session);
#endif
 free(*session);*session=NULL;
}

/* The graph image and private scheduler descriptor have separate versions.
 * Reject stale scratch layouts before buffer binding or device execution. */
static bool mitos_vulkan_module_entry(const uint32_t *spirv,size_t bytes) {
 bool found=false;size_t words=bytes/4;
 char expected[48];snprintf(expected,sizeof(expected),"mv_v%u_persistent_s%u",MV_VERSION,MV_SCHEDULER_VERSION);
 for(size_t at=5;at<words;) {
  uint32_t count=spirv[at]>>16,opcode=spirv[at]&0xffffu;
  if(!count || count>words-at) return false;
  if(opcode==15u && count>=4u && spirv[at+1]==5u) {
   const char *name=(const char *)(spirv+at+3);
   if(!memchr(name,0,(count-3u)*4u)) return false;
   if(strcmp(name,expected) || found) return false;
   found=true;
  }
  at+=count;
 }
 return found;
}

int mitos_vulkan_session_init(MitosVulkanSession **out,const uint32_t *spirv,size_t spirv_bytes,
 uint32_t device_index,char *diagnostic,size_t capacity) {
 if(diagnostic && capacity) diagnostic[0]='\0';
 if(!out || *out || !spirv || spirv_bytes<20 || spirv_bytes%4 || spirv[0]!=0x07230203u
  || (!diagnostic && capacity))
  return mitos_vulkan_error(diagnostic,capacity,MITOS_VULKAN_INVALID_ARGUMENT,"invalid Vulkan session output or shader");
 if(!mitos_vulkan_module_entry(spirv,spirv_bytes))
  return mitos_vulkan_error(diagnostic,capacity,MITOS_VULKAN_INVALID_ARGUMENT,
   "kernel module does not provide indexed ABI %u scheduler ABI %u; rebuild with tools/build_delta_shader.py",MV_VERSION,MV_SCHEDULER_VERSION);
#if !defined(__linux__)
 (void)device_index;
 return mitos_vulkan_error(diagnostic,capacity,MITOS_VULKAN_UNSUPPORTED_PLATFORM,"Vulkan execution requires Linux loader support");
#else
 MitosVulkanCapabilities caps;
 int status=mitos_vulkan_probe(device_index,&caps,diagnostic,capacity);if(status) return status;
 if(caps.effective_api_version<VK_API_VERSION_1_2 || !caps.shader_int64
  || caps.max_descriptor_set_storage_buffers<2 || caps.max_per_stage_descriptor_storage_buffers<2
  || caps.max_storage_buffer_range<MV_SCRATCH_WORDS*4u)
  return mitos_vulkan_error(diagnostic,capacity,MITOS_VULKAN_INVALID_ARGUMENT,"indexed shader requires Vulkan 1.2, shaderInt64 and a fitting storage buffer");
 if(caps.max_compute_shared_memory_size<MV_SCHEDULER_SHARED_BYTES)
  return mitos_vulkan_error(diagnostic,capacity,MITOS_VULKAN_INVALID_ARGUMENT,
   "indexed shader requires %u bytes of compute shared memory; selected device supports %u",
   MV_SCHEDULER_SHARED_BYTES,caps.max_compute_shared_memory_size);
 MitosVulkanSession *session=calloc(1,sizeof(*session));
 if(!session) return mitos_vulkan_error(diagnostic,capacity,MITOS_VULKAN_OUT_OF_MEMORY,"cannot allocate Vulkan session");
 session->loader=dlopen("libvulkan.so.1",RTLD_NOW|RTLD_LOCAL);
 if(!session->loader) {free(session);return mitos_vulkan_error(diagnostic,capacity,MITOS_VULKAN_LOADER_ERROR,"cannot load libvulkan.so.1");}
 /* Resolve every destructor before creating any object. */
#define MV_LOAD(name) session->name=(PFN_##name)dlsym(session->loader,#name);
 MV_FUNCTIONS(MV_LOAD)
#undef MV_LOAD
#define MV_REQUIRE(name) if(!session->name) {status=mitos_vulkan_error(diagnostic,capacity,MITOS_VULKAN_LOADER_ERROR,"missing Vulkan trampoline %s",#name);mitos_vulkan_session_deinit(&session);return status;}
 MV_FUNCTIONS(MV_REQUIRE)
#undef MV_REQUIRE
#define MV_DECLARE(name) PFN_##name name=session->name;
 MV_FUNCTIONS(MV_DECLARE)
#undef MV_DECLARE
 VkInstance instance=VK_NULL_HANDLE;VkDevice device=VK_NULL_HANDLE;
 VkShaderModule shader=VK_NULL_HANDLE;VkDescriptorSetLayout descriptor_layout=VK_NULL_HANDLE;
 VkPipelineLayout pipeline_layout=VK_NULL_HANDLE;VkPipeline pipeline=VK_NULL_HANDLE;
 VkPhysicalDevice *devices=NULL;VkResult result=VK_SUCCESS;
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
  || !features.shaderInt64 || family==UINT32_MAX
  || properties.limits.maxComputeWorkGroupInvocations<32 || properties.limits.maxComputeWorkGroupSize[0]<32) {
  status=mitos_vulkan_error(diagnostic,capacity,MITOS_VULKAN_NO_DEVICE,"device identity/features changed after capability probe");goto done;
 }
 float priority=1;VkDeviceQueueCreateInfo qci={.sType=VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO,.queueFamilyIndex=family,.queueCount=1,.pQueuePriorities=&priority};
 VkPhysicalDeviceFeatures enable={.shaderInt64=VK_TRUE};
 VkDeviceCreateInfo dci={.sType=VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO,.queueCreateInfoCount=1,.pQueueCreateInfos=&qci,.pEnabledFeatures=&enable};
 MV_CHECK(vkCreateDevice(physical,&dci,NULL,&device));VkQueue queue;vkGetDeviceQueue(device,family,0,&queue);
 VkShaderModuleCreateInfo sci={.sType=VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO,.codeSize=spirv_bytes,.pCode=spirv};
 MV_CHECK(vkCreateShaderModule(device,&sci,NULL,&shader));
 VkDescriptorSetLayoutBinding bindings[2]={
  {.binding=0,.descriptorType=VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,.descriptorCount=1,.stageFlags=VK_SHADER_STAGE_COMPUTE_BIT},
  {.binding=1,.descriptorType=VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,.descriptorCount=1,.stageFlags=VK_SHADER_STAGE_COMPUTE_BIT}};
 VkDescriptorSetLayoutCreateInfo slci={.sType=VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO,.bindingCount=2,.pBindings=bindings};
 MV_CHECK(vkCreateDescriptorSetLayout(device,&slci,NULL,&descriptor_layout));
 VkPipelineLayoutCreateInfo plci={.sType=VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO,.setLayoutCount=1,.pSetLayouts=&descriptor_layout};
 MV_CHECK(vkCreatePipelineLayout(device,&plci,NULL,&pipeline_layout));
 {
  char entry[48];snprintf(entry,sizeof(entry),"mv_v%u_persistent_s%u",MV_VERSION,MV_SCHEDULER_VERSION);
  VkComputePipelineCreateInfo pci={.sType=VK_STRUCTURE_TYPE_COMPUTE_PIPELINE_CREATE_INFO,.stage={.sType=VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO,.stage=VK_SHADER_STAGE_COMPUTE_BIT,.module=shader,.pName=entry},.layout=pipeline_layout};
  result=vkCreateComputePipelines(device,VK_NULL_HANDLE,1,&pci,NULL,&pipeline);
  if(result!=VK_SUCCESS) {
   status=mitos_vulkan_error(diagnostic,capacity,
    result==VK_ERROR_OUT_OF_HOST_MEMORY||result==VK_ERROR_OUT_OF_DEVICE_MEMORY?MITOS_VULKAN_OUT_OF_MEMORY:MITOS_VULKAN_API_ERROR,
    "vkCreateComputePipelines entry %s failed (VkResult %d); build the complete module with tools/build_delta_shader.py; caller graph not imported",entry,(int)result);
   goto done;
  }
 }
 session->physical=physical;session->properties=properties;
 session->queue=queue;session->family=family;
 done:
 session->instance=instance;session->device=device;session->shader=shader;
 session->descriptor_layout=descriptor_layout;session->pipeline_layout=pipeline_layout;
 session->pipeline=pipeline;
 free(devices);
 if(status) mitos_vulkan_session_deinit(&session);
 else *out=session;
#undef MV_CHECK
 return status;
#endif
}

enum { MV_KERNELS_PER_QUEUE_SUBMIT=8 };

int mitos_vulkan_net_reduce(MitosVulkanSession *session,uint32_t *words,size_t count,
 const MitosVulkanRunConfig *config,MitosVulkanRunStats *stats,char *diagnostic,size_t capacity) {
 if(stats) memset(stats,0,sizeof(*stats));
 if(!stats || (!diagnostic && capacity))
  return mitos_vulkan_error(diagnostic,capacity,MITOS_VULKAN_INVALID_ARGUMENT,"Vulkan run stats output and diagnostic storage must be valid");
 int status=mitos_vulkan_net_validate(words,count,diagnostic,capacity);
 if(status) return status;
 if(!session || !config || !config->steps_per_dispatch || !config->max_dispatches || !config->max_steps
  || !config->max_buffer_bytes
  || config->max_steps>UINT32_MAX-words[H_STEPS]
  || config->max_steps>UINT32_MAX-words[H_DISPATCHES])
  return mitos_vulkan_error(diagnostic,capacity,MITOS_VULKAN_INVALID_ARGUMENT,"invalid Vulkan session, limits, or exhausted counters");
#if !defined(__linux__)
 return mitos_vulkan_error(diagnostic,capacity,MITOS_VULKAN_UNSUPPORTED_PLATFORM,"Vulkan execution requires Linux loader support");
#else
 if(session->failed)
  return mitos_vulkan_error(diagnostic,capacity,MITOS_VULKAN_API_ERROR,"Vulkan session is closed after failure or cancellation");
 if(count>session->properties.limits.maxStorageBufferRange/4)
  return mitos_vulkan_error(diagnostic,capacity,MITOS_VULKAN_INVALID_ARGUMENT,"graph exceeds session device storage buffer range");
#define MV_DECLARE(name) PFN_##name name=session->name;
 MV_FUNCTIONS(MV_DECLARE)
#undef MV_DECLARE
 VkDevice device=session->device;VkPhysicalDevice physical=session->physical;
 VkPhysicalDeviceProperties properties=session->properties;
 VkQueue queue=session->queue;uint32_t family=session->family;
 VkDescriptorSetLayout descriptor_layout=session->descriptor_layout;
 VkPipelineLayout pipeline_layout=session->pipeline_layout;
 VkPipeline pipeline=session->pipeline;
 VkBuffer buffer=VK_NULL_HANDLE;VkDeviceMemory memory=VK_NULL_HANDLE;
 VkDescriptorPool descriptor_pool=VK_NULL_HANDLE;VkCommandPool command_pool=VK_NULL_HANDLE;
 VkFence fence=VK_NULL_HANDLE;void *mapped=NULL;VkResult result=VK_SUCCESS;
#define MV_CHECK(call) do {result=(call);if(result!=VK_SUCCESS) {status=mitos_vulkan_error(diagnostic,capacity, \
 result==VK_ERROR_OUT_OF_HOST_MEMORY||result==VK_ERROR_OUT_OF_DEVICE_MEMORY?MITOS_VULKAN_OUT_OF_MEMORY:MITOS_VULKAN_API_ERROR, \
 "%s failed (VkResult %d); caller graph not imported",#call,(int)result);goto done;}} while(0)
 VkDeviceSize scratch_offset=count*4;
 VkDeviceSize alignment=properties.limits.minStorageBufferOffsetAlignment;
 VkDeviceSize padding=alignment?(alignment-scratch_offset%alignment)%alignment:0;
 if(scratch_offset>config->max_buffer_bytes || padding>config->max_buffer_bytes-scratch_offset
  || MV_SCRATCH_WORDS*4u>config->max_buffer_bytes-scratch_offset-padding) {
  status=mitos_vulkan_error(diagnostic,capacity,MITOS_VULKAN_OUT_OF_MEMORY,"graph and scheduler exceed Vulkan buffer byte budget");goto done;
 }
 scratch_offset+=padding;
 VkDeviceSize storage_bytes=scratch_offset+MV_SCRATCH_WORDS*4u;
 VkBufferCreateInfo bci={.sType=VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO,.size=storage_bytes,.usage=VK_BUFFER_USAGE_STORAGE_BUFFER_BIT,.sharingMode=VK_SHARING_MODE_EXCLUSIVE};
 MV_CHECK(vkCreateBuffer(device,&bci,NULL,&buffer));VkMemoryRequirements requirements;vkGetBufferMemoryRequirements(device,buffer,&requirements);
 if(requirements.size>config->max_buffer_bytes) {
  status=mitos_vulkan_error(diagnostic,capacity,MITOS_VULKAN_OUT_OF_MEMORY,"aligned Vulkan allocation exceeds buffer byte budget");goto done;
 }
 VkPhysicalDeviceMemoryProperties mp;vkGetPhysicalDeviceMemoryProperties(physical,&mp);
 uint32_t memory_type=UINT32_MAX;unsigned memory_score=0;bool coherent=false;
 for(uint32_t i=0;i<mp.memoryTypeCount;i++) if((requirements.memoryTypeBits&(1u<<i)) && (mp.memoryTypes[i].propertyFlags&VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT)) {
  VkMemoryPropertyFlags flags=mp.memoryTypes[i].propertyFlags;
  /* This session does not enable AMD device-coherent memory. */
  if(flags&VK_MEMORY_PROPERTY_DEVICE_COHERENT_BIT_AMD) continue;
  bool candidate=(flags&VK_MEMORY_PROPERTY_HOST_COHERENT_BIT)!=0;
  /* The completed graph is read back on the CPU. Cached memory avoids
   * uncached reads of the entire image; explicit visibility handles either
   * coherence mode. Retain the first compatible type at each score. */
  unsigned score=((flags&VK_MEMORY_PROPERTY_HOST_CACHED_BIT)?2u:0u)+(candidate?1u:0u);
  if(memory_type==UINT32_MAX || score>memory_score) {
   memory_type=i;memory_score=score;coherent=candidate;if(score==3u) break;
  }
 }
 if(memory_type==UINT32_MAX) {status=mitos_vulkan_error(diagnostic,capacity,MITOS_VULKAN_OUT_OF_MEMORY,"no host-visible storage buffer memory type");goto done;}
 VkMemoryAllocateInfo mai={.sType=VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,.allocationSize=requirements.size,.memoryTypeIndex=memory_type};
 MV_CHECK(vkAllocateMemory(device,&mai,NULL,&memory));MV_CHECK(vkBindBufferMemory(device,buffer,memory,0));
 MV_CHECK(vkMapMemory(device,memory,0,VK_WHOLE_SIZE,0,&mapped));memcpy(mapped,words,count*4);
 memset((unsigned char *)mapped+scratch_offset,0,MV_SCRATCH_WORDS*4u);
 uint32_t *scratch=(uint32_t *)((unsigned char *)mapped+scratch_offset);
 for(uint32_t i=0;i<words[H_HOST_COUNT];i++) {
  const uint32_t *record=&words[words[H_HOST_OFF]+i*MV_QUEUE_WORDS];
  if(record[3]!=MV_HOST_PENDING_PURE && record[3]!=MV_HOST_PENDING_ORDERED) continue;
  if(scratch[S_HOST_COUNT]==S_HOST_CAP) {
   status=mitos_vulkan_error(diagnostic,capacity,MITOS_VULKAN_INVALID_ARGUMENT,"pending host manifest exceeds bounded scheduler capacity");goto done;
  }
  memcpy(&scratch[S_HOST_RECORDS+scratch[S_HOST_COUNT]++*MV_QUEUE_WORDS],record,MV_QUEUE_WORDS*4u);
 }
 VkMappedMemoryRange range={.sType=VK_STRUCTURE_TYPE_MAPPED_MEMORY_RANGE,.memory=memory,.offset=0,.size=VK_WHOLE_SIZE};
 VkMappedMemoryRange header_range=mv_control_range(memory,requirements.size,0,MV_HEADER*4u,properties.limits.nonCoherentAtomSize);
 VkMappedMemoryRange stop_range=mv_control_range(memory,requirements.size,scratch_offset+S_STOP*4u,4u,properties.limits.nonCoherentAtomSize);
 VkDescriptorPoolSize pool_size={.type=VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,.descriptorCount=2};
 VkDescriptorPoolCreateInfo dpci={.sType=VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO,.maxSets=1,.poolSizeCount=1,.pPoolSizes=&pool_size};
 MV_CHECK(vkCreateDescriptorPool(device,&dpci,NULL,&descriptor_pool));
 VkDescriptorSetAllocateInfo dsai={.sType=VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO,.descriptorPool=descriptor_pool,.descriptorSetCount=1,.pSetLayouts=&descriptor_layout};
 VkDescriptorSet descriptor;MV_CHECK(vkAllocateDescriptorSets(device,&dsai,&descriptor));
 VkDescriptorBufferInfo dbi[2]={{.buffer=buffer,.offset=0,.range=count*4},
  {.buffer=buffer,.offset=scratch_offset,.range=MV_SCRATCH_WORDS*4u}};
 VkWriteDescriptorSet writes[2]={
  {.sType=VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET,.dstSet=descriptor,.dstBinding=0,.descriptorCount=1,.descriptorType=VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,.pBufferInfo=&dbi[0]},
  {.sType=VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET,.dstSet=descriptor,.dstBinding=1,.descriptorCount=1,.descriptorType=VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,.pBufferInfo=&dbi[1]}};
 vkUpdateDescriptorSets(device,2,writes,0,NULL);
 VkCommandPoolCreateInfo cpci={.sType=VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO,.queueFamilyIndex=family};
 MV_CHECK(vkCreateCommandPool(device,&cpci,NULL,&command_pool));
 VkCommandBufferAllocateInfo cbai={.sType=VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO,.commandPool=command_pool,.level=VK_COMMAND_BUFFER_LEVEL_PRIMARY,.commandBufferCount=1};
 VkCommandBuffer command;MV_CHECK(vkAllocateCommandBuffers(device,&cbai,&command));
 VkFenceCreateInfo fci={.sType=VK_STRUCTURE_TYPE_FENCE_CREATE_INFO};MV_CHECK(vkCreateFence(device,&fci,NULL,&fence));
 uint32_t initial_steps=words[H_STEPS];
 uint32_t *d=mapped;
 /* Each kernel runs at most 64 complete scheduler cycles in one workgroup and
  * uniformly loads/saves the ABI-1 scheduler prefix. A bounded queue submission
  * contains eight such kernels, with explicit compute-to-compute visibility.
  * Reaching S_STOP or a terminal state makes the remaining recorded kernels
  * no-ops except for their truthful device dispatch accounting. All claim,
  * select, rewrite and retire participants fit via strided lanes; shader
  * buffer/shared-memory/execution barriers never synchronize workgroups.
  * Every kernel ends without live claims. The barriers below publish the saved
  * prefix between kernels and between the final kernel and host checkpoint. */
 VkCommandBufferBeginInfo begin={.sType=VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO};
 MV_CHECK(vkBeginCommandBuffer(command,&begin));
 VkMemoryBarrier before={.sType=VK_STRUCTURE_TYPE_MEMORY_BARRIER,.srcAccessMask=VK_ACCESS_HOST_WRITE_BIT|VK_ACCESS_SHADER_WRITE_BIT,.dstAccessMask=VK_ACCESS_SHADER_READ_BIT|VK_ACCESS_SHADER_WRITE_BIT};
 vkCmdPipelineBarrier(command,VK_PIPELINE_STAGE_HOST_BIT|VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT,VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT,0,1,&before,0,NULL,0,NULL);
 vkCmdBindDescriptorSets(command,VK_PIPELINE_BIND_POINT_COMPUTE,pipeline_layout,0,1,&descriptor,0,NULL);
 vkCmdBindPipeline(command,VK_PIPELINE_BIND_POINT_COMPUTE,pipeline);
 VkMemoryBarrier between={.sType=VK_STRUCTURE_TYPE_MEMORY_BARRIER,.srcAccessMask=VK_ACCESS_SHADER_WRITE_BIT,.dstAccessMask=VK_ACCESS_SHADER_READ_BIT|VK_ACCESS_SHADER_WRITE_BIT};
 for(uint32_t kernel=0;kernel<MV_KERNELS_PER_QUEUE_SUBMIT;kernel++) {
  vkCmdDispatch(command,1,1,1);
  if(kernel+1<MV_KERNELS_PER_QUEUE_SUBMIT)
   vkCmdPipelineBarrier(command,VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT,VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT,0,1,&between,0,NULL,0,NULL);
 }
 VkMemoryBarrier after={.sType=VK_STRUCTURE_TYPE_MEMORY_BARRIER,.srcAccessMask=VK_ACCESS_SHADER_WRITE_BIT,.dstAccessMask=VK_ACCESS_HOST_READ_BIT|VK_ACCESS_HOST_WRITE_BIT};
 vkCmdPipelineBarrier(command,VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT,VK_PIPELINE_STAGE_HOST_BIT,0,1,&after,0,NULL,0,NULL);
 MV_CHECK(vkEndCommandBuffer(command));
 VkSubmitInfo submit={.sType=VK_STRUCTURE_TYPE_SUBMIT_INFO,.commandBufferCount=1,.pCommandBuffers=&command};
 /* Publish the complete upload before any partial invalidation. Between
  * fences the host observes only the header and updates the stop control. */
 if(!coherent) MV_CHECK(vkFlushMappedMemoryRanges(device,1,&range));
 for(uint32_t dispatch=0;dispatch<config->max_dispatches;dispatch++) {
  if(d[H_STATE]==MV_FAILED || d[H_STATE]==MV_CANCELLED || d[H_STATE]==MV_BOUNDARY || d[H_STATE]==MV_QUIESCENT) break;
  uint32_t remaining=config->max_steps-(d[H_STEPS]-initial_steps);if(!remaining) break;
  stats->logical_checkpoints++;
  uint32_t steps=remaining<config->steps_per_dispatch?remaining:config->steps_per_dispatch;
  /* The stop atom also contains device-owned scheduler words. Refresh it
   * before the host write so its flush cannot replay stale adjacent words. */
  if(!coherent) MV_CHECK(vkInvalidateMappedMemoryRanges(device,1,&stop_range));
  uint32_t stop=d[H_STEPS]+steps;scratch[S_STOP]=stop;
  if(!coherent) MV_CHECK(vkFlushMappedMemoryRanges(device,1,&stop_range));
  while(d[H_STEPS]<stop) {
   if(d[H_STATE]==MV_FAILED || d[H_STATE]==MV_CANCELLED || d[H_STATE]==MV_BOUNDARY || d[H_STATE]==MV_QUIESCENT) break;
   if(config->cancel && config->cancel(config->cancel_context)) {
    d[H_CANCEL]=1;d[H_STATE]=MV_CANCELLED;
    /* Preserve these host writes across final full-image invalidation. */
    if(!coherent) MV_CHECK(vkFlushMappedMemoryRanges(device,1,&header_range));
    break;
   }
   MV_CHECK(vkResetFences(device,1,&fence));
   stats->queue_submit_calls++;
   MV_CHECK(vkQueueSubmit(queue,1,&submit,fence));
   stats->fence_wait_calls++;
   MV_CHECK(vkWaitForFences(device,1,&fence,VK_TRUE,UINT64_MAX));
   if(!coherent) MV_CHECK(vkInvalidateMappedMemoryRanges(device,1,&header_range));
  }
 }
 /* Every successful submission has retired. Make the complete image visible
  * before its existing validation and publication to the caller. */
 if(!coherent) MV_CHECK(vkInvalidateMappedMemoryRanges(device,1,&range));
 status=mitos_vulkan_net_validate(mapped,count,diagnostic,capacity);
 if(!status) memcpy(words,mapped,count*4);
 done:
 /* A failed submit/fence may still own the lease. Drain it before freeing
  * transient descriptors, commands and storage; successful fences already did. */
 if(status) vkDeviceWaitIdle(device);
 bool cancelled=!status && words[H_STATE]==MV_CANCELLED;
 if(fence) vkDestroyFence(device,fence,NULL);
 if(command_pool) vkDestroyCommandPool(device,command_pool,NULL);
 if(descriptor_pool) vkDestroyDescriptorPool(device,descriptor_pool,NULL);
 if(mapped) vkUnmapMemory(device,memory);
 if(buffer) vkDestroyBuffer(device,buffer,NULL);
 if(memory) vkFreeMemory(device,memory,NULL);
 if(status || cancelled) session->failed=true;
#undef MV_CHECK
 return status;
#endif
}
#if defined(__linux__)
#undef MV_FUNCTIONS
#endif
