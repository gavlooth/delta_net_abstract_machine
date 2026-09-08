#define VK_NO_PROTOTYPES
#include <vulkan/vulkan.h>

#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "csource/mitos_vulkan_bridge.h"
/* Reuse the production indexed validator/allocation implementation in this
 * owned test translation unit; the Vulkan session implementation is linked. */
#include "csource/mitos_vulkan_net.c"

#define PROBE_VK_FUNCTIONS(X) \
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

/* Test-only mirror of the private, owned session layout. The production object
 * is created/deinitialized by its public API; only its dispatch pointers are
 * replaced between those calls. */
typedef struct ProbeSession {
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
#define PROBE_MEMBER(name) PFN_##name name;
    PROBE_VK_FUNCTIONS(PROBE_MEMBER)
#undef PROBE_MEMBER
} ProbeSession;

static PFN_vkQueueSubmit real_queue_submit;
static PFN_vkDeviceWaitIdle real_device_wait_idle;
static unsigned submit_wrapper_calls;
static unsigned wait_wrapper_calls;
static unsigned device_wait_idle_calls;

static VKAPI_ATTR VkResult VKAPI_CALL fail_queue_submit(
    VkQueue queue, uint32_t count, const VkSubmitInfo *submits, VkFence fence) {
    (void)queue; (void)count; (void)submits; (void)fence;
    ++submit_wrapper_calls;
    return VK_ERROR_DEVICE_LOST;
}

static VKAPI_ATTR VkResult VKAPI_CALL counting_queue_submit(
    VkQueue queue, uint32_t count, const VkSubmitInfo *submits, VkFence fence) {
    ++submit_wrapper_calls;
    return real_queue_submit(queue, count, submits, fence);
}

static VKAPI_ATTR VkResult VKAPI_CALL fail_wait(
    VkDevice device, uint32_t count, const VkFence *fences,
    VkBool32 wait_all, uint64_t timeout) {
    (void)device; (void)count; (void)fences; (void)wait_all; (void)timeout;
    ++wait_wrapper_calls;
    return VK_TIMEOUT;
}

static VKAPI_ATTR VkResult VKAPI_CALL counting_device_wait_idle(VkDevice device) {
    ++device_wait_idle_calls;
    return real_device_wait_idle(device);
}

static unsigned char *read_bytes(const char *path, size_t *size) {
    FILE *stream = fopen(path, "rb");
    assert(stream != NULL);
    assert(fseek(stream, 0, SEEK_END) == 0);
    long length = ftell(stream);
    assert(length > 0);
    assert(fseek(stream, 0, SEEK_SET) == 0);
    unsigned char *bytes = malloc((size_t)length);
    assert(bytes != NULL);
    assert(fread(bytes, 1, (size_t)length, stream) == (size_t)length);
    assert(fclose(stream) == 0);
    *size = (size_t)length;
    return bytes;
}

static MitosVulkanSession *open_session(const unsigned char *shader,
                                        size_t shader_size) {
    MitosVulkanSession *session = NULL;
    char diagnostic[512];
    int status = mitos_vulkan_session_init(&session, (const uint32_t *)shader,
        shader_size, MITOS_VULKAN_AUTO_DEVICE, diagnostic, sizeof(diagnostic));
    if (status != MITOS_VULKAN_SUCCESS) {
        fprintf(stderr, "session init status=%d diagnostic=%s\n", status, diagnostic);
        exit(1);
    }
    assert(session != NULL);
    return session;
}

static void assert_poisoned_rejects(MitosVulkanSession *session,
                                    uint32_t *graph, size_t word_count,
                                    const MitosVulkanRunConfig *config) {
    char diagnostic[512];
    MitosVulkanRunStats retry = {UINT64_MAX, UINT64_MAX, UINT64_MAX};
    int status = mitos_vulkan_net_reduce(session, graph, word_count, config,
        &retry, diagnostic, sizeof(diagnostic));
    assert(status == MITOS_VULKAN_API_ERROR);
    assert(strstr(diagnostic, "session is closed after failure or cancellation") != NULL);
    assert(retry.logical_checkpoints == 0);
    assert(retry.queue_submit_calls == 0);
    assert(retry.fence_wait_calls == 0);
}

int main(int argc, char **argv) {
    assert(argc == 3);
    size_t shader_size = 0, graph_size = 0;
    unsigned char *shader = read_bytes(argv[1], &shader_size);
    unsigned char *graph_bytes = read_bytes(argv[2], &graph_size);
    assert(shader_size % 4 == 0 && graph_size % 4 == 0);
    size_t word_count = graph_size / 4;
    uint32_t *original = malloc(graph_size);
    uint32_t *working = malloc(graph_size);
    assert(original != NULL && working != NULL);
    memcpy(original, graph_bytes, graph_size);
    char diagnostic[512];
    assert(mitos_vulkan_net_validate(original, word_count,
        diagnostic, sizeof(diagnostic)) == MITOS_VULKAN_SUCCESS);

    MitosVulkanRunConfig config = {
        .steps_per_dispatch = 64,
        .max_dispatches = 2,
        .max_steps = 128,
        .max_buffer_bytes = 64u * 1024u * 1024u,
    };

    memcpy(working, original, graph_size);
    MitosVulkanSession *submit_session = open_session(shader, shader_size);
    ProbeSession *submit_probe = (ProbeSession *)submit_session;
    submit_wrapper_calls = 0;
    submit_probe->vkQueueSubmit = fail_queue_submit;
    MitosVulkanRunStats submit_stats = {UINT64_MAX, UINT64_MAX, UINT64_MAX};
    int submit_status = mitos_vulkan_net_reduce(submit_session, working,
        word_count, &config, &submit_stats, diagnostic, sizeof(diagnostic));
    assert(submit_status == MITOS_VULKAN_API_ERROR);
    assert(strstr(diagnostic, "vkQueueSubmit") != NULL);
    assert(submit_stats.queue_submit_calls == 1);
    assert(submit_stats.fence_wait_calls == 0);
    assert(submit_wrapper_calls == 1);
    assert(memcmp(working, original, graph_size) == 0);
    assert(submit_probe->failed);
    assert_poisoned_rejects(submit_session, working, word_count, &config);
    printf("submit_failure status=%d checkpoints=%llu queue_submit_calls=%llu fence_wait_calls=%llu wrapper_submits=%u graph_unchanged=1 poisoned=1\n",
        submit_status,
        (unsigned long long)submit_stats.logical_checkpoints,
        (unsigned long long)submit_stats.queue_submit_calls,
        (unsigned long long)submit_stats.fence_wait_calls,
        submit_wrapper_calls);
    mitos_vulkan_session_deinit(&submit_session);
    assert(submit_session == NULL);

    memcpy(working, original, graph_size);
    MitosVulkanSession *wait_session = open_session(shader, shader_size);
    ProbeSession *wait_probe = (ProbeSession *)wait_session;
    real_queue_submit = wait_probe->vkQueueSubmit;
    real_device_wait_idle = wait_probe->vkDeviceWaitIdle;
    submit_wrapper_calls = 0;
    wait_wrapper_calls = 0;
    device_wait_idle_calls = 0;
    wait_probe->vkQueueSubmit = counting_queue_submit;
    wait_probe->vkWaitForFences = fail_wait;
    wait_probe->vkDeviceWaitIdle = counting_device_wait_idle;
    MitosVulkanRunStats wait_stats = {UINT64_MAX, UINT64_MAX, UINT64_MAX};
    int wait_status = mitos_vulkan_net_reduce(wait_session, working,
        word_count, &config, &wait_stats, diagnostic, sizeof(diagnostic));
    assert(wait_status == MITOS_VULKAN_API_ERROR);
    assert(strstr(diagnostic, "vkWaitForFences") != NULL);
    assert(wait_stats.queue_submit_calls == 1);
    assert(wait_stats.fence_wait_calls == 1);
    assert(submit_wrapper_calls == 1);
    /* RunStats counts the failed wait attempt. Error cleanup separately calls
     * the real device-wide drain before command/fence/buffer destruction. */
    assert(wait_wrapper_calls == 1);
    assert(device_wait_idle_calls == 1);
    assert(memcmp(working, original, graph_size) == 0);
    assert(wait_probe->failed);
    assert_poisoned_rejects(wait_session, working, word_count, &config);
    printf("wait_failure status=%d checkpoints=%llu queue_submit_calls=%llu fence_wait_calls=%llu wrapper_submits=%u wrapper_waits=%u cleanup_device_wait_idle_calls=%u graph_unchanged=1 poisoned=1\n",
        wait_status,
        (unsigned long long)wait_stats.logical_checkpoints,
        (unsigned long long)wait_stats.queue_submit_calls,
        (unsigned long long)wait_stats.fence_wait_calls,
        submit_wrapper_calls, wait_wrapper_calls, device_wait_idle_calls);
    mitos_vulkan_session_deinit(&wait_session);
    assert(wait_session == NULL);

    free(working);
    free(original);
    free(graph_bytes);
    free(shader);
    return 0;
}
