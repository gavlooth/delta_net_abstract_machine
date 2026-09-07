#ifndef MITOS_VULKAN_BRIDGE_H
#define MITOS_VULKAN_BRIDGE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define MITOS_VULKAN_CAPABILITIES_ABI_VERSION 1u
#define MITOS_VULKAN_AUTO_DEVICE UINT32_MAX
#define MITOS_VULKAN_NAME_CAPACITY 256u
#define MITOS_VULKAN_MAX_MEMORY_TYPES 32u
#define MITOS_VULKAN_MAX_MEMORY_HEAPS 16u

enum {
    MITOS_VULKAN_SUCCESS = 0,
    MITOS_VULKAN_INVALID_ARGUMENT = 1,
    MITOS_VULKAN_UNSUPPORTED_PLATFORM = 2,
    MITOS_VULKAN_LOADER_ERROR = 3,
    MITOS_VULKAN_API_ERROR = 4,
    MITOS_VULKAN_NO_DEVICE = 5,
    MITOS_VULKAN_OUT_OF_MEMORY = 6
};

/* Native C layout, not packed and not a serialization format. All scalar
 * members have fixed widths; flags use Vulkan's numeric bit values and booleans
 * are 0/1. Consumers must use this exact ABI version and sizeof this structure.
 * Version fields are raw Vulkan encodings; driver_version is vendor-specific.
 * Byte limits are not allocation promises. Memory types/heaps describe the
 * device, not a particular buffer's memoryTypeBits or currently free memory.
 */
typedef struct MitosVulkanCapabilities {
    uint32_t abi_version;
    uint32_t struct_size;
    uint32_t loader_api_version;
    uint32_t instance_api_version;
    uint32_t device_api_version;
    uint32_t effective_api_version;
    uint32_t physical_device_count;
    uint32_t device_index;
    uint32_t device_type;
    uint32_t vendor_id;
    uint32_t device_id;
    uint32_t driver_version;
    uint32_t compute_queue_family;
    uint32_t compute_queue_count;
    uint32_t compute_queue_flags;
    uint32_t properties2_available;
    uint32_t shader_int64;
    uint32_t shader_int16;
    uint32_t shader_buffer_int64_atomics;
    uint32_t shader_shared_int64_atomics;
    uint32_t vulkan_memory_model;
    uint32_t vulkan_memory_model_device_scope;
    uint32_t vulkan_memory_model_availability_visibility_chains;
    /* Advertised extension names, even when the feature is also core. A
     * pre-1.2 logical device must enable the relevant extension explicitly. */
    uint32_t shader_atomic_int64_extension;
    uint32_t vulkan_memory_model_extension;
    uint32_t driver_properties_available;
    uint32_t driver_id;
    uint32_t maintenance3_properties_available;
    uint32_t max_per_set_descriptors;
    uint32_t subgroup_properties_available;
    uint32_t subgroup_size;
    uint32_t subgroup_supported_stages;
    uint32_t subgroup_supported_operations;
    uint32_t subgroup_quad_operations_in_all_stages;
    uint32_t max_compute_shared_memory_size;
    uint32_t max_compute_work_group_invocations;
    uint32_t max_compute_work_group_count[3];
    uint32_t max_compute_work_group_size[3];
    uint32_t max_storage_buffer_range;
    uint32_t max_uniform_buffer_range;
    uint32_t max_push_constants_size;
    uint32_t max_memory_allocation_count;
    uint32_t max_bound_descriptor_sets;
    uint32_t max_per_stage_descriptor_storage_buffers;
    uint32_t max_per_stage_descriptor_storage_images;
    uint32_t max_per_stage_resources;
    uint32_t max_descriptor_set_storage_buffers;
    uint32_t max_descriptor_set_storage_buffers_dynamic;
    uint32_t max_descriptor_set_storage_images;
    uint32_t max_texel_buffer_elements;
    uint32_t max_image_dimension_1d;
    uint32_t max_image_dimension_2d;
    uint32_t max_image_dimension_3d;
    uint32_t max_image_array_layers;
    uint32_t shader_storage_image_extended_formats;
    uint32_t shader_storage_image_read_without_format;
    uint32_t shader_storage_image_write_without_format;
    uint32_t memory_type_count;
    uint32_t memory_heap_count;
    uint64_t max_memory_allocation_size;
    uint64_t min_memory_map_alignment;
    uint64_t min_storage_buffer_offset_alignment;
    uint64_t min_uniform_buffer_offset_alignment;
    uint64_t min_texel_buffer_offset_alignment;
    uint64_t non_coherent_atom_size;
    uint64_t buffer_image_granularity;
    uint64_t optimal_buffer_copy_offset_alignment;
    uint64_t optimal_buffer_copy_row_pitch_alignment;
    uint64_t memory_heap_size[MITOS_VULKAN_MAX_MEMORY_HEAPS];
    uint32_t memory_heap_flags[MITOS_VULKAN_MAX_MEMORY_HEAPS];
    uint32_t memory_type_property_flags[MITOS_VULKAN_MAX_MEMORY_TYPES];
    uint32_t memory_type_heap_index[MITOS_VULKAN_MAX_MEMORY_TYPES];
    char device_name[MITOS_VULKAN_NAME_CAPACITY];
    char driver_name[MITOS_VULKAN_NAME_CAPACITY];
    char driver_info[MITOS_VULKAN_NAME_CAPACITY];
    uint8_t driver_conformance_version[4];
} MitosVulkanCapabilities;

/* Linux implementation: compile mitos_vulkan_bridge.c as C11 with Vulkan SDK
 * headers (Vulkan 1.2 or newer) and link libdl (-ldl). Do NOT link libvulkan:
 * libvulkan.so.1 is loaded only during this call. Other platforms return
 * MITOS_VULKAN_UNSUPPORTED_PLATFORM without loading a driver.
 *
 * UINT32_MAX selects a compute-capable discrete GPU, then an integrated GPU,
 * in enumeration order within each class. It never auto-selects CPU, virtual,
 * or OTHER devices. An explicit enumeration index may select any device type,
 * but it must have a nonempty compute queue. Indices are local to this probe's
 * enumeration; a later instance must re-enumerate and verify device identity.
 *
 * Return 0 means capability query succeeded, NOT that required shader features
 * are present, that a logical device can be created, or that reduction ran.
 * Feature values describe support, not enabled logical-device features.
 * Optional properties are zero when their *_available flag is zero. Querying
 * shader-specific storage image formats still requires format-property queries.
 * No VkDevice, buffer, shader, host-pointer upload, or retained handle is made.
 * All temporary allocations, the instance, and the loader are released before
 * return. Output is caller-owned and contains no pointers; no release call is
 * needed. Concurrent callers share no bridge state.
 *
 * out must point to a writable full-sized structure. Whenever out is non-NULL,
 * it is zero-initialized (with abi_version/struct_size populated) even on error.
 * Other fields are committed only on success. diagnostic may be NULL only if
 * diagnostic_capacity is zero. With positive capacity it is always terminated;
 * truncation never changes control flow or return status. Success writes an
 * empty diagnostic. Output and diagnostic storage must not overlap.
 */
int mitos_vulkan_probe(uint32_t device_index, MitosVulkanCapabilities *out,
                       char *diagnostic, size_t diagnostic_capacity);

/* Indexed graph ABI is defined in mitos_vulkan_layout.h. Only little-endian
 * hosts are accepted. All APIs leave the original caller graph unchanged on
 * driver/validation errors. A successful bounded run publishes a validated
 * graph checkpoint, including when its state is FAILED/CANCELLED/BOUNDARY.
 * No effect handlers are called by this library, and no CPU reduction fallback
 * exists. The reference entry must be requested explicitly by its caller. */
typedef struct MitosVulkanNetLimits {
    uint32_t node_capacity, port_capacity, wire_capacity, link_capacity;
    uint32_t root_capacity, queue_capacity, host_capacity;
    uint32_t metadata_words;
} MitosVulkanNetLimits;

typedef struct MitosVulkanRunConfig {
    /* Each logical checkpoint admits at most steps_per_dispatch semantic
     * rewrites. max_dispatches caps those checkpoints, not shader commands or
     * queue submissions; one checkpoint may need several of either. */
    uint32_t steps_per_dispatch;
    uint32_t max_dispatches;
    uint32_t max_steps;
    /* Hard cap for graph, scheduler scratch and Vulkan allocation padding. */
    uint64_t max_buffer_bytes;
    /* Called only between completed queue submissions. Nonzero requests
     * cancellation. It must not mutate the graph or perform language effects. */
    int (*cancel)(void *);
    void *cancel_context;
} MitosVulkanRunConfig;

/* Counts of entered logical checkpoints and attempted host API calls remain
 * valid when reduction returns an error. Calls that fail are included; the
 * returned status identifies their outcome. Device-authored shader-dispatch
 * accounting remains in the indexed image. */
typedef struct MitosVulkanRunStats {
    uint64_t logical_checkpoints;
    uint64_t queue_submit_calls;
    uint64_t fence_wait_calls;
} MitosVulkanRunStats;

uint32_t *mitos_vulkan_net_create(const MitosVulkanNetLimits *limits,
                                 size_t *word_count);
void mitos_vulkan_net_free(uint32_t *words);
/* Scheduler storage size, before device-specific buffer alignment/padding. */
size_t mitos_vulkan_net_scratch_bytes(void);
int mitos_vulkan_net_validate(const uint32_t *words, size_t word_count,
                              char *diagnostic, size_t capacity);
int mitos_vulkan_net_reference(uint32_t *words, size_t word_count,
                               uint32_t steps, char *diagnostic, size_t capacity);
/* An exclusive, address-stable session owns one validated device and immutable
 * persistent shader/pipeline. Initialize a NULL pointer once; deinit consumes
 * and NULLs it, including after errors. No concurrent/reentrant use.
 * The shader is borrowed only during init, and must be the trusted module from:
 * python3 tools/build_delta_shader.py -o build/delta_net.spv
 * Runtime requires Vulkan >=1.2 and shaderInt64, not any 64-bit atomics.
 * Compile bridge + mitos_vulkan_net.c as C11 and link -ldl.
 *
 * Configuration has no shader/device mutation: use a new execution/session to
 * change either identity. Initialization failure leaves the pointer NULL.
 * Each reduce call releases its graph/scratch/padding allocation before return.
 * stats is required, is zeroed before validation, and retains entered
 * checkpoints plus attempted host API call counts on every return.
 * Driver/lease errors and cancellation poison the session, which rejects
 * further reduction until deinit. Never retry unpublished work after an error.
 * Shut down any host workers before destroying
 * graph/session owners; deinit releases retained device resources exactly once,
 * also for poisoned sessions.
 */
typedef struct MitosVulkanSession MitosVulkanSession;
int mitos_vulkan_session_init(MitosVulkanSession **session,
                              const uint32_t *spirv, size_t spirv_bytes,
                              uint32_t device_index, char *diagnostic, size_t capacity);
void mitos_vulkan_session_deinit(MitosVulkanSession **session);
int mitos_vulkan_net_reduce(MitosVulkanSession *session,
                            uint32_t *words, size_t word_count,
                            const MitosVulkanRunConfig *config,
                            MitosVulkanRunStats *stats,
                            char *diagnostic, size_t capacity);

#ifdef __cplusplus
}
#endif

#endif
