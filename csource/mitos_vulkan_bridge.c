#include "mitos_vulkan_bridge.h"

#include <stdarg.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if defined(__linux__)
#include <dlfcn.h>
#define VK_NO_PROTOTYPES
#include <vulkan/vulkan.h>
#endif

static int mitos_vulkan_error(char *diagnostic, size_t capacity, int status,
                              const char *format, ...) {
    if (diagnostic != NULL && capacity != 0) {
        va_list arguments;
        va_start(arguments, format);
        vsnprintf(diagnostic, capacity, format, arguments);
        va_end(arguments);
        diagnostic[capacity - 1] = '\0';
    }
    return status;
}

#if defined(__linux__)
static void *mitos_vulkan_array(uint32_t count, size_t item_size) {
    if (count != 0 && item_size > SIZE_MAX / (size_t)count) return NULL;
    return malloc((size_t)count * item_size);
}

/* Enumerations may grow between the count and data queries. VK_INCOMPLETE
 * requires a new count query; a partial extension list is never authoritative. */
static VkResult mitos_vulkan_extensions(
    PFN_vkEnumerateInstanceExtensionProperties enumerate_instance,
    PFN_vkEnumerateDeviceExtensionProperties enumerate_device,
    VkPhysicalDevice device, VkExtensionProperties **out, uint32_t *count) {
    *out = NULL;
    *count = 0;
    for (;;) {
        uint32_t capacity = 0;
        VkResult result = device == VK_NULL_HANDLE
            ? enumerate_instance(NULL, &capacity, NULL)
            : enumerate_device(device, NULL, &capacity, NULL);
        if (result != VK_SUCCESS) return result;
        if (capacity == 0) return VK_SUCCESS;
        VkExtensionProperties *items =
            mitos_vulkan_array(capacity, sizeof(*items));
        if (items == NULL) return VK_ERROR_OUT_OF_HOST_MEMORY;
        result = device == VK_NULL_HANDLE
            ? enumerate_instance(NULL, &capacity, items)
            : enumerate_device(device, NULL, &capacity, items);
        if (result == VK_SUCCESS) {
            *out = items;
            *count = capacity;
            return VK_SUCCESS;
        }
        free(items);
        if (result != VK_INCOMPLETE) return result;
    }
}

static int mitos_vulkan_has_extension(const VkExtensionProperties *extensions,
                                      uint32_t count, const char *name) {
    for (uint32_t i = 0; i < count; ++i) {
        if (strncmp(extensions[i].extensionName, name,
                    VK_MAX_EXTENSION_NAME_SIZE) == 0) return 1;
    }
    return 0;
}

static VkResult mitos_vulkan_devices(PFN_vkEnumeratePhysicalDevices enumerate,
                                     VkInstance instance, VkPhysicalDevice **out,
                                     uint32_t *count) {
    *out = NULL;
    *count = 0;
    for (;;) {
        uint32_t capacity = 0;
        VkResult result = enumerate(instance, &capacity, NULL);
        if (result != VK_SUCCESS) return result;
        if (capacity == 0) return VK_SUCCESS;
        VkPhysicalDevice *items =
            mitos_vulkan_array(capacity, sizeof(*items));
        if (items == NULL) return VK_ERROR_OUT_OF_HOST_MEMORY;
        result = enumerate(instance, &capacity, items);
        if (result == VK_SUCCESS) {
            *out = items;
            *count = capacity;
            return VK_SUCCESS;
        }
        free(items);
        if (result != VK_INCOMPLETE) return result;
    }
}

/* The queue-family count for a physical device is invariant across queries. */
static int mitos_vulkan_compute_queue(
    PFN_vkGetPhysicalDeviceQueueFamilyProperties query, VkPhysicalDevice device,
    uint32_t *family, VkQueueFamilyProperties *properties) {
    uint32_t count = 0;
    *family = UINT32_MAX;
    query(device, &count, NULL);
    if (count == 0) return MITOS_VULKAN_SUCCESS;
    VkQueueFamilyProperties *queues = mitos_vulkan_array(count, sizeof(*queues));
    if (queues == NULL) return MITOS_VULKAN_OUT_OF_MEMORY;
    query(device, &count, queues);
    for (uint32_t i = 0; i < count; ++i) {
        if (queues[i].queueCount == 0 || !(queues[i].queueFlags & VK_QUEUE_COMPUTE_BIT))
            continue;
        if (*family == UINT32_MAX || !(queues[i].queueFlags & VK_QUEUE_GRAPHICS_BIT)) {
            *family = i;
            *properties = queues[i];
            if (!(queues[i].queueFlags & VK_QUEUE_GRAPHICS_BIT)) break;
        }
    }
    free(queues);
    return MITOS_VULKAN_SUCCESS;
}

static void mitos_vulkan_copy_name(char *destination, size_t capacity,
                                   const char *source, size_t source_capacity) {
    size_t length = 0;
    while (length < source_capacity && length + 1 < capacity && source[length] != '\0')
        ++length;
    memcpy(destination, source, length);
    destination[length] = '\0';
}
#endif

int mitos_vulkan_probe(uint32_t device_index, MitosVulkanCapabilities *out,
                       char *diagnostic, size_t diagnostic_capacity) {
    if (out != NULL) {
        memset(out, 0, sizeof(*out));
        out->abi_version = MITOS_VULKAN_CAPABILITIES_ABI_VERSION;
        out->struct_size = (uint32_t)sizeof(*out);
    }
    if (diagnostic != NULL && diagnostic_capacity != 0) diagnostic[0] = '\0';
    if (out == NULL || (diagnostic == NULL && diagnostic_capacity != 0))
        return mitos_vulkan_error(diagnostic, diagnostic_capacity,
                                  MITOS_VULKAN_INVALID_ARGUMENT,
                                  "Vulkan probe requires output and valid diagnostic storage");
#if !defined(__linux__)
    (void)device_index;
    return mitos_vulkan_error(diagnostic, diagnostic_capacity,
                              MITOS_VULKAN_UNSUPPORTED_PLATFORM,
                              "Vulkan dynamic loading is implemented only for Linux");
#else
    int status = MITOS_VULKAN_SUCCESS;
    VkResult result = VK_SUCCESS;
    void *loader = dlopen("libvulkan.so.1", RTLD_NOW | RTLD_LOCAL);
    if (loader == NULL) {
        const char *reason = dlerror();
        return mitos_vulkan_error(diagnostic, diagnostic_capacity,
                                  MITOS_VULKAN_LOADER_ERROR, "Cannot load libvulkan.so.1: %s",
                                  reason != NULL ? reason : "dynamic loader failed");
    }
    VkInstance instance = VK_NULL_HANDLE;
    VkPhysicalDevice *devices = NULL;
    VkExtensionProperties *extensions = NULL;
    uint32_t extension_count = 0;
    PFN_vkGetInstanceProcAddr get_proc =
        (PFN_vkGetInstanceProcAddr)dlsym(loader, "vkGetInstanceProcAddr");
    /* Resolve the loader trampoline before creating the instance so cleanup is
     * possible even if instance-specific entry-point resolution fails. */
    PFN_vkDestroyInstance destroy_instance =
        (PFN_vkDestroyInstance)dlsym(loader, "vkDestroyInstance");
#define MITOS_VK_FAIL(code, ...) do { \
    status = mitos_vulkan_error(diagnostic, diagnostic_capacity, code, __VA_ARGS__); \
    goto cleanup; \
} while (0)
#define MITOS_VK_RESULT(operation) do { \
    if (result != VK_SUCCESS) \
        MITOS_VK_FAIL(result == VK_ERROR_OUT_OF_HOST_MEMORY ? MITOS_VULKAN_OUT_OF_MEMORY \
                                                            : MITOS_VULKAN_API_ERROR, \
                      "%s failed (VkResult %d)", operation, (int)result); \
} while (0)
#define MITOS_VK_LOAD(type, name) \
    type name = (type)get_proc(instance, #name); \
    if (name == NULL) MITOS_VK_FAIL(MITOS_VULKAN_LOADER_ERROR, "Missing Vulkan entry point %s", #name)
    if (get_proc == NULL || destroy_instance == NULL)
        MITOS_VK_FAIL(MITOS_VULKAN_LOADER_ERROR,
                      "Vulkan loader lacks vkGetInstanceProcAddr or vkDestroyInstance");
    MITOS_VK_LOAD(PFN_vkCreateInstance, vkCreateInstance);
    MITOS_VK_LOAD(PFN_vkEnumerateInstanceExtensionProperties, vkEnumerateInstanceExtensionProperties);
    PFN_vkEnumerateInstanceVersion enumerate_version =
        (PFN_vkEnumerateInstanceVersion)get_proc(VK_NULL_HANDLE, "vkEnumerateInstanceVersion");
    uint32_t loader_version = VK_API_VERSION_1_0;
    if (enumerate_version != NULL) {
        result = enumerate_version(&loader_version);
        MITOS_VK_RESULT("vkEnumerateInstanceVersion");
    }
    uint32_t instance_version = loader_version < VK_API_VERSION_1_2
        ? loader_version : VK_API_VERSION_1_2;
    const char *instance_extension = VK_KHR_GET_PHYSICAL_DEVICE_PROPERTIES_2_EXTENSION_NAME;
    uint32_t enable_properties2 = 0;
    if (instance_version < VK_API_VERSION_1_1) {
        result = mitos_vulkan_extensions(vkEnumerateInstanceExtensionProperties, NULL,
                                         VK_NULL_HANDLE, &extensions, &extension_count);
        MITOS_VK_RESULT("vkEnumerateInstanceExtensionProperties");
        enable_properties2 = (uint32_t)mitos_vulkan_has_extension(
            extensions, extension_count, instance_extension);
        free(extensions);
        extensions = NULL;
    }
    VkApplicationInfo application = {
        .sType = VK_STRUCTURE_TYPE_APPLICATION_INFO,
        .pApplicationName = "Mitos Vulkan capability probe",
        .apiVersion = instance_version
    };
    VkInstanceCreateInfo create_info = {
        .sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO,
        .pApplicationInfo = &application,
        .enabledExtensionCount = enable_properties2,
        .ppEnabledExtensionNames = enable_properties2 ? &instance_extension : NULL
    };
    result = vkCreateInstance(&create_info, NULL, &instance);
    MITOS_VK_RESULT("vkCreateInstance");
    MITOS_VK_LOAD(PFN_vkEnumeratePhysicalDevices, vkEnumeratePhysicalDevices);
    MITOS_VK_LOAD(PFN_vkGetPhysicalDeviceProperties, vkGetPhysicalDeviceProperties);
    MITOS_VK_LOAD(PFN_vkGetPhysicalDeviceFeatures, vkGetPhysicalDeviceFeatures);
    MITOS_VK_LOAD(PFN_vkGetPhysicalDeviceMemoryProperties, vkGetPhysicalDeviceMemoryProperties);
    MITOS_VK_LOAD(PFN_vkGetPhysicalDeviceQueueFamilyProperties, vkGetPhysicalDeviceQueueFamilyProperties);
    MITOS_VK_LOAD(PFN_vkEnumerateDeviceExtensionProperties, vkEnumerateDeviceExtensionProperties);
    PFN_vkGetPhysicalDeviceFeatures2 get_features2 = NULL;
    PFN_vkGetPhysicalDeviceProperties2 get_properties2 = NULL;
    if (instance_version >= VK_API_VERSION_1_1 || enable_properties2) {
        get_features2 = (PFN_vkGetPhysicalDeviceFeatures2)get_proc(instance,
            instance_version >= VK_API_VERSION_1_1 ? "vkGetPhysicalDeviceFeatures2"
                                                  : "vkGetPhysicalDeviceFeatures2KHR");
        get_properties2 = (PFN_vkGetPhysicalDeviceProperties2)get_proc(instance,
            instance_version >= VK_API_VERSION_1_1 ? "vkGetPhysicalDeviceProperties2"
                                                  : "vkGetPhysicalDeviceProperties2KHR");
        if (get_features2 == NULL || get_properties2 == NULL)
            MITOS_VK_FAIL(MITOS_VULKAN_LOADER_ERROR,
                          "Vulkan properties2 was available but its query entry points are missing");
    }
    uint32_t device_count = 0;
    result = mitos_vulkan_devices(vkEnumeratePhysicalDevices, instance, &devices, &device_count);
    MITOS_VK_RESULT("vkEnumeratePhysicalDevices");
    if (device_index != UINT32_MAX && device_index >= device_count)
        MITOS_VK_FAIL(MITOS_VULKAN_NO_DEVICE, "Vulkan device index %u is outside device count %u",
                      device_index, device_count);
    uint32_t selected = UINT32_MAX;
    uint32_t selected_family = UINT32_MAX;
    int selected_rank = 0;
    VkPhysicalDeviceProperties properties = {0};
    VkQueueFamilyProperties queue = {0};
    for (uint32_t i = 0; i < device_count; ++i) {
        if (device_index != UINT32_MAX && i != device_index) continue;
        VkPhysicalDeviceProperties candidate;
        vkGetPhysicalDeviceProperties(devices[i], &candidate);
        int rank = candidate.deviceType == VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU ? 2
                 : candidate.deviceType == VK_PHYSICAL_DEVICE_TYPE_INTEGRATED_GPU ? 1 : 0;
        if (device_index == UINT32_MAX && rank <= selected_rank) continue;
        uint32_t family;
        VkQueueFamilyProperties candidate_queue = {0};
        int queue_status = mitos_vulkan_compute_queue(vkGetPhysicalDeviceQueueFamilyProperties,
                                                      devices[i], &family, &candidate_queue);
        if (queue_status != MITOS_VULKAN_SUCCESS)
            MITOS_VK_FAIL(queue_status, "Cannot allocate Vulkan queue-family properties");
        if (family == UINT32_MAX) continue;
        selected = i;
        selected_rank = rank;
        selected_family = family;
        properties = candidate;
        queue = candidate_queue;
    }
    if (selected == UINT32_MAX) {
        if (device_index == UINT32_MAX)
            MITOS_VK_FAIL(MITOS_VULKAN_NO_DEVICE,
                          "No compute-capable integrated/discrete Vulkan GPU among %u devices; software/virtual fallback is disabled",
                          device_count);
        MITOS_VK_FAIL(MITOS_VULKAN_NO_DEVICE, "Vulkan device %u has no nonempty compute queue", device_index);
    }
    VkPhysicalDevice device = devices[selected];
    result = mitos_vulkan_extensions(NULL, vkEnumerateDeviceExtensionProperties, device,
                                     &extensions, &extension_count);
    MITOS_VK_RESULT("vkEnumerateDeviceExtensionProperties");
    MitosVulkanCapabilities caps = {0};
    caps.abi_version = MITOS_VULKAN_CAPABILITIES_ABI_VERSION;
    caps.struct_size = (uint32_t)sizeof(caps);
    caps.loader_api_version = loader_version;
    caps.instance_api_version = instance_version;
    caps.device_api_version = properties.apiVersion;
    caps.effective_api_version = properties.apiVersion < instance_version
        ? properties.apiVersion : instance_version;
    caps.physical_device_count = device_count;
    caps.device_index = selected;
    caps.device_type = (uint32_t)properties.deviceType;
    caps.vendor_id = properties.vendorID;
    caps.device_id = properties.deviceID;
    caps.driver_version = properties.driverVersion;
    caps.compute_queue_family = selected_family;
    caps.compute_queue_count = queue.queueCount;
    caps.compute_queue_flags = queue.queueFlags;
    caps.properties2_available = get_features2 != NULL;
    caps.shader_atomic_int64_extension = (uint32_t)mitos_vulkan_has_extension(
        extensions, extension_count, VK_KHR_SHADER_ATOMIC_INT64_EXTENSION_NAME);
    caps.vulkan_memory_model_extension = (uint32_t)mitos_vulkan_has_extension(
        extensions, extension_count, VK_KHR_VULKAN_MEMORY_MODEL_EXTENSION_NAME);
    VkPhysicalDeviceFeatures features = {0};
    VkPhysicalDeviceShaderAtomicInt64Features atomics = {
        .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_SHADER_ATOMIC_INT64_FEATURES
    };
    VkPhysicalDeviceVulkanMemoryModelFeatures memory_model = {
        .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_MEMORY_MODEL_FEATURES
    };
    if (get_features2 != NULL) {
        VkPhysicalDeviceFeatures2 features2 = {.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2};
        if (caps.effective_api_version >= VK_API_VERSION_1_2 || caps.shader_atomic_int64_extension) {
            atomics.pNext = features2.pNext;
            features2.pNext = &atomics;
        }
        if (caps.effective_api_version >= VK_API_VERSION_1_2 || caps.vulkan_memory_model_extension) {
            memory_model.pNext = features2.pNext;
            features2.pNext = &memory_model;
        }
        get_features2(device, &features2);
        features = features2.features;
    } else {
        vkGetPhysicalDeviceFeatures(device, &features);
    }
    caps.shader_int64 = features.shaderInt64 == VK_TRUE;
    caps.shader_int16 = features.shaderInt16 == VK_TRUE;
    caps.shader_buffer_int64_atomics = atomics.shaderBufferInt64Atomics == VK_TRUE;
    caps.shader_shared_int64_atomics = atomics.shaderSharedInt64Atomics == VK_TRUE;
    caps.vulkan_memory_model = memory_model.vulkanMemoryModel == VK_TRUE;
    caps.vulkan_memory_model_device_scope = memory_model.vulkanMemoryModelDeviceScope == VK_TRUE;
    caps.vulkan_memory_model_availability_visibility_chains =
        memory_model.vulkanMemoryModelAvailabilityVisibilityChains == VK_TRUE;
    VkPhysicalDeviceDriverProperties driver = {.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DRIVER_PROPERTIES};
    VkPhysicalDeviceMaintenance3Properties maintenance = {
        .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_MAINTENANCE_3_PROPERTIES
    };
    VkPhysicalDeviceSubgroupProperties subgroup = {.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_SUBGROUP_PROPERTIES};
    if (get_properties2 != NULL) {
        VkPhysicalDeviceProperties2 properties2 = {.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2};
        caps.driver_properties_available = caps.effective_api_version >= VK_API_VERSION_1_2 ||
            mitos_vulkan_has_extension(extensions, extension_count, VK_KHR_DRIVER_PROPERTIES_EXTENSION_NAME);
        caps.maintenance3_properties_available = caps.effective_api_version >= VK_API_VERSION_1_1 ||
            mitos_vulkan_has_extension(extensions, extension_count, VK_KHR_MAINTENANCE_3_EXTENSION_NAME);
        caps.subgroup_properties_available = caps.effective_api_version >= VK_API_VERSION_1_1;
        if (caps.driver_properties_available) {
            driver.pNext = properties2.pNext;
            properties2.pNext = &driver;
        }
        if (caps.maintenance3_properties_available) {
            maintenance.pNext = properties2.pNext;
            properties2.pNext = &maintenance;
        }
        if (caps.subgroup_properties_available) {
            subgroup.pNext = properties2.pNext;
            properties2.pNext = &subgroup;
        }
        get_properties2(device, &properties2);
    }
    caps.driver_id = (uint32_t)driver.driverID;
    caps.driver_conformance_version[0] = driver.conformanceVersion.major;
    caps.driver_conformance_version[1] = driver.conformanceVersion.minor;
    caps.driver_conformance_version[2] = driver.conformanceVersion.subminor;
    caps.driver_conformance_version[3] = driver.conformanceVersion.patch;
    caps.max_per_set_descriptors = maintenance.maxPerSetDescriptors;
    caps.max_memory_allocation_size = maintenance.maxMemoryAllocationSize;
    caps.subgroup_size = subgroup.subgroupSize;
    caps.subgroup_supported_stages = subgroup.supportedStages;
    caps.subgroup_supported_operations = subgroup.supportedOperations;
    caps.subgroup_quad_operations_in_all_stages = subgroup.quadOperationsInAllStages == VK_TRUE;
    const VkPhysicalDeviceLimits *limits = &properties.limits;
    caps.max_compute_shared_memory_size = limits->maxComputeSharedMemorySize;
    caps.max_compute_work_group_invocations = limits->maxComputeWorkGroupInvocations;
    for (uint32_t axis = 0; axis < 3; ++axis) {
        caps.max_compute_work_group_count[axis] = limits->maxComputeWorkGroupCount[axis];
        caps.max_compute_work_group_size[axis] = limits->maxComputeWorkGroupSize[axis];
    }
    caps.max_storage_buffer_range = limits->maxStorageBufferRange;
    caps.max_uniform_buffer_range = limits->maxUniformBufferRange;
    caps.max_push_constants_size = limits->maxPushConstantsSize;
    caps.max_memory_allocation_count = limits->maxMemoryAllocationCount;
    caps.max_bound_descriptor_sets = limits->maxBoundDescriptorSets;
    caps.max_per_stage_descriptor_storage_buffers = limits->maxPerStageDescriptorStorageBuffers;
    caps.max_per_stage_descriptor_storage_images = limits->maxPerStageDescriptorStorageImages;
    caps.max_per_stage_resources = limits->maxPerStageResources;
    caps.max_descriptor_set_storage_buffers = limits->maxDescriptorSetStorageBuffers;
    caps.max_descriptor_set_storage_buffers_dynamic = limits->maxDescriptorSetStorageBuffersDynamic;
    caps.max_descriptor_set_storage_images = limits->maxDescriptorSetStorageImages;
    caps.max_texel_buffer_elements = limits->maxTexelBufferElements;
    caps.max_image_dimension_1d = limits->maxImageDimension1D;
    caps.max_image_dimension_2d = limits->maxImageDimension2D;
    caps.max_image_dimension_3d = limits->maxImageDimension3D;
    caps.max_image_array_layers = limits->maxImageArrayLayers;
    caps.shader_storage_image_extended_formats = features.shaderStorageImageExtendedFormats == VK_TRUE;
    caps.shader_storage_image_read_without_format = features.shaderStorageImageReadWithoutFormat == VK_TRUE;
    caps.shader_storage_image_write_without_format = features.shaderStorageImageWriteWithoutFormat == VK_TRUE;
    caps.min_memory_map_alignment = (uint64_t)limits->minMemoryMapAlignment;
    caps.min_storage_buffer_offset_alignment = limits->minStorageBufferOffsetAlignment;
    caps.min_uniform_buffer_offset_alignment = limits->minUniformBufferOffsetAlignment;
    caps.min_texel_buffer_offset_alignment = limits->minTexelBufferOffsetAlignment;
    caps.non_coherent_atom_size = limits->nonCoherentAtomSize;
    caps.buffer_image_granularity = limits->bufferImageGranularity;
    caps.optimal_buffer_copy_offset_alignment = limits->optimalBufferCopyOffsetAlignment;
    caps.optimal_buffer_copy_row_pitch_alignment = limits->optimalBufferCopyRowPitchAlignment;
    VkPhysicalDeviceMemoryProperties memory;
    vkGetPhysicalDeviceMemoryProperties(device, &memory);
    if (memory.memoryTypeCount > MITOS_VULKAN_MAX_MEMORY_TYPES ||
        memory.memoryHeapCount > MITOS_VULKAN_MAX_MEMORY_HEAPS)
        MITOS_VK_FAIL(MITOS_VULKAN_API_ERROR, "Vulkan returned invalid memory type/heap counts");
    caps.memory_type_count = memory.memoryTypeCount;
    caps.memory_heap_count = memory.memoryHeapCount;
    for (uint32_t i = 0; i < memory.memoryHeapCount; ++i) {
        caps.memory_heap_size[i] = memory.memoryHeaps[i].size;
        caps.memory_heap_flags[i] = memory.memoryHeaps[i].flags;
    }
    for (uint32_t i = 0; i < memory.memoryTypeCount; ++i) {
        caps.memory_type_property_flags[i] = memory.memoryTypes[i].propertyFlags;
        caps.memory_type_heap_index[i] = memory.memoryTypes[i].heapIndex;
    }
    mitos_vulkan_copy_name(caps.device_name, sizeof(caps.device_name),
                           properties.deviceName, sizeof(properties.deviceName));
    mitos_vulkan_copy_name(caps.driver_name, sizeof(caps.driver_name),
                           driver.driverName, sizeof(driver.driverName));
    mitos_vulkan_copy_name(caps.driver_info, sizeof(caps.driver_info),
                           driver.driverInfo, sizeof(driver.driverInfo));
    *out = caps;
cleanup:
    free(extensions);
    free(devices);
    if (instance != VK_NULL_HANDLE) destroy_instance(instance, NULL);
    dlclose(loader);
#undef MITOS_VK_LOAD
#undef MITOS_VK_RESULT
#undef MITOS_VK_FAIL
    return status;
#endif
}

#include "mitos_vulkan_dispatch.inc"
