// SPDX-License-Identifier: GPL-3.0-or-later
#define VK_NO_PROTOTYPES
#define VK_USE_PLATFORM_METAL_EXT
#include "Vulkan.h"
#include "libretro_vulkan.h"
#include <dlfcn.h>
#include <mutex>
#include <vector>

namespace vulkan {
namespace {

// The host links no Vulkan library. Every function comes from the one it was
// told to load.
#define FUNCTIONS(X)                                                           \
  X(DestroyInstance)                                                           \
  X(EnumeratePhysicalDevices)                                                  \
  X(GetPhysicalDeviceMemoryProperties)                                         \
  X(GetDeviceProcAddr)                                                         \
  X(DestroyDevice)                                                             \
  X(DeviceWaitIdle)                                                            \
  X(CreateCommandPool)                                                         \
  X(DestroyCommandPool)                                                        \
  X(AllocateCommandBuffers)                                                    \
  X(BeginCommandBuffer)                                                        \
  X(EndCommandBuffer)                                                          \
  X(CmdPipelineBarrier)                                                        \
  X(CmdCopyImage)                                                              \
  X(QueueSubmit)                                                               \
  X(CreateFence)                                                               \
  X(DestroyFence)                                                              \
  X(WaitForFences)                                                             \
  X(ResetFences)                                                               \
  X(CreateImage)                                                               \
  X(DestroyImage)                                                              \
  X(GetImageMemoryRequirements)                                                \
  X(AllocateMemory)                                                            \
  X(FreeMemory)                                                                \
  X(BindImageMemory)                                                           \
  X(ExportMetalObjectsEXT)

struct Target {
  VkImage image;
  VkDeviceMemory memory;
  void *texture;
};

struct State {
#define X(name) PFN_vk##name name;
  FUNCTIONS(X)
#undef X
  const retro_hw_render_context_negotiation_interface_vulkan *negotiation;
  VkInstance instance;
  retro_vulkan_context context;
  retro_hw_render_interface_vulkan interface;
  VkCommandPool pool;
  VkCommandBuffer commands;
  VkFence fence;
  // What the core handed over for the frame it is about to present.
  const retro_vulkan_image *image;
  std::vector<VkSemaphore> waits;
  std::vector<VkCommandBuffer> coreCommands;
  VkSemaphore signal;
  // Size of the core's frame the targets were made for. Zero before that.
  unsigned width, height;
  Target targets[FOLIO_VIDEO_BUFFERS][FOLIO_MAX_SCREENS];
};

PFN_vkGetInstanceProcAddr getInstanceProcAddr;
State state{};
// Cores may submit from a thread of their own, and a queue takes one
// submission at a time.
std::mutex queueLock;

void RETRO_CALLCONV setImage(void *, const retro_vulkan_image *image,
                             uint32_t count, const VkSemaphore *semaphores,
                             uint32_t) {
  // The source queue family is ignored: the core is given one queue, so the
  // image never changes owner.
  state.image = image;
  state.waits.assign(semaphores, semaphores + count);
}
// The host keeps nothing of a frame once it has been presented, so there is
// one sync index and never anything to wait for.
uint32_t RETRO_CALLCONV syncIndex(void *) { return 0; }
uint32_t RETRO_CALLCONV syncIndexMask(void *) { return 1; }
void RETRO_CALLCONV waitSyncIndex(void *) {}
void RETRO_CALLCONV setCommandBuffers(void *, uint32_t count,
                                      const VkCommandBuffer *commands) {
  state.coreCommands.assign(commands, commands + count);
}
void RETRO_CALLCONV lockQueue(void *) { queueLock.lock(); }
void RETRO_CALLCONV unlockQueue(void *) { queueLock.unlock(); }
void RETRO_CALLCONV setSignalSemaphore(void *, VkSemaphore semaphore) {
  state.signal = semaphore;
}

VkImageMemoryBarrier barrier(VkImage image, VkImageSubresourceRange range,
                             VkImageLayout from, VkImageLayout to,
                             VkAccessFlags before, VkAccessFlags after) {
  VkImageMemoryBarrier b{VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER};
  b.srcAccessMask = before;
  b.dstAccessMask = after;
  b.oldLayout = from;
  b.newLayout = to;
  b.srcQueueFamilyIndex = b.dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED;
  b.image = image;
  b.subresourceRange = range;
  return b;
}

// One image per screen per video buffer, each exported as a Metal texture.
bool createTargets(VkFormat format, unsigned width, unsigned height,
                   int referenceWidth, const FolioRect *screens,
                   int screenCount) {
  VkDevice device = state.context.device;
  VkPhysicalDeviceMemoryProperties memory;
  state.GetPhysicalDeviceMemoryProperties(state.context.gpu, &memory);
  for (auto &buffer : state.targets)
    for (int s = 0; s < screenCount; s++) {
      Target &target = buffer[s];
      VkExportMetalObjectCreateInfoEXT exported{
          VK_STRUCTURE_TYPE_EXPORT_METAL_OBJECT_CREATE_INFO_EXT};
      exported.exportObjectType = VK_EXPORT_METAL_OBJECT_TYPE_METAL_TEXTURE_BIT_EXT;
      VkImageCreateInfo info{VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO, &exported};
      info.imageType = VK_IMAGE_TYPE_2D;
      info.format = format;
      info.extent = {uint32_t(screens[s].width) * width / referenceWidth,
                     uint32_t(screens[s].height) * width / referenceWidth, 1};
      info.mipLevels = info.arrayLayers = 1;
      info.samples = VK_SAMPLE_COUNT_1_BIT;
      info.tiling = VK_IMAGE_TILING_OPTIMAL;
      info.usage = VK_IMAGE_USAGE_TRANSFER_DST_BIT | VK_IMAGE_USAGE_SAMPLED_BIT;
      if (state.CreateImage(device, &info, nullptr, &target.image))
        return false;
      VkMemoryRequirements needs;
      state.GetImageMemoryRequirements(device, target.image, &needs);
      VkMemoryAllocateInfo allocation{VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO};
      allocation.allocationSize = needs.size;
      allocation.memoryTypeIndex = UINT32_MAX;
      for (uint32_t i = 0; i < memory.memoryTypeCount; i++)
        if ((needs.memoryTypeBits & 1u << i) &&
            (memory.memoryTypes[i].propertyFlags &
             VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT)) {
          allocation.memoryTypeIndex = i;
          break;
        }
      if (allocation.memoryTypeIndex == UINT32_MAX ||
          state.AllocateMemory(device, &allocation, nullptr, &target.memory) ||
          state.BindImageMemory(device, target.image, target.memory, 0))
        return false;
      VkExportMetalTextureInfoEXT texture{
          VK_STRUCTURE_TYPE_EXPORT_METAL_TEXTURE_INFO_EXT};
      texture.image = target.image;
      texture.plane = VK_IMAGE_ASPECT_PLANE_0_BIT;
      VkExportMetalObjectsInfoEXT objects{
          VK_STRUCTURE_TYPE_EXPORT_METAL_OBJECTS_INFO_EXT, &texture};
      state.ExportMetalObjectsEXT(device, &objects);
      if (!(target.texture = texture.mtlTexture))
        return false;
    }
  state.width = width;
  state.height = height;
  return true;
}

} // namespace

bool load(const char *library) {
  if (!library)
    return false;
  if (!getInstanceProcAddr)
    if (void *handle = dlopen(library, RTLD_LOCAL | RTLD_NOW))
      getInstanceProcAddr = (PFN_vkGetInstanceProcAddr)dlsym(
          handle, "vkGetInstanceProcAddr");
  return getInstanceProcAddr != nullptr;
}

bool negotiate(const retro_hw_render_context_negotiation_interface *interface) {
  if (!interface || interface->interface_type !=
                        RETRO_HW_RENDER_CONTEXT_NEGOTIATION_INTERFACE_VULKAN)
    return false;
  state.negotiation =
      (const retro_hw_render_context_negotiation_interface_vulkan *)interface;
  return true;
}

const char *start() {
  // Version 1 of the negotiation: the frontend makes the instance and the
  // core makes the device, so that it can enable what its renderer wants.
  auto negotiation = state.negotiation;
  if (!negotiation || !negotiation->create_device)
    return "The core did not offer to create a Vulkan device.";
  VkApplicationInfo application{VK_STRUCTURE_TYPE_APPLICATION_INFO};
  application.apiVersion = VK_API_VERSION_1_1;
  VkInstanceCreateInfo instanceInfo{VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO};
  instanceInfo.pApplicationInfo = negotiation->get_application_info
                                      ? negotiation->get_application_info()
                                      : &application;
  auto createInstance =
      (PFN_vkCreateInstance)getInstanceProcAddr(nullptr, "vkCreateInstance");
  if (!createInstance ||
      createInstance(&instanceInfo, nullptr, &state.instance))
    return "The Vulkan instance could not be created.";
#define X(name)                                                                \
  state.name =                                                                 \
      (PFN_vk##name)getInstanceProcAddr(state.instance, "vk" #name);           \
  if (!state.name)                                                             \
    return "The Vulkan library lacks vk" #name ".";
  FUNCTIONS(X)
#undef X

  VkPhysicalDevice gpu = nullptr;
  uint32_t one = 1;
  state.EnumeratePhysicalDevices(state.instance, &one, &gpu);
  if (!gpu)
    return "No graphics device supports Vulkan.";
  // Exporting an image as a Metal texture is how frames reach the renderer.
  const char *extensions[] = {VK_EXT_METAL_OBJECTS_EXTENSION_NAME};
  VkPhysicalDeviceFeatures features{};
  if (!negotiation->create_device(&state.context, state.instance, gpu, nullptr,
                                  getInstanceProcAddr, extensions, 1, nullptr,
                                  0, &features))
    return "The core could not create a Vulkan device.";

  VkDevice device = state.context.device;
  VkCommandPoolCreateInfo poolInfo{VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO};
  poolInfo.flags = VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT;
  poolInfo.queueFamilyIndex = state.context.queue_family_index;
  VkCommandBufferAllocateInfo commandInfo{
      VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO};
  commandInfo.level = VK_COMMAND_BUFFER_LEVEL_PRIMARY;
  commandInfo.commandBufferCount = 1;
  VkFenceCreateInfo fenceInfo{VK_STRUCTURE_TYPE_FENCE_CREATE_INFO};
  if (state.CreateCommandPool(device, &poolInfo, nullptr, &state.pool) ||
      (commandInfo.commandPool = state.pool,
       state.AllocateCommandBuffers(device, &commandInfo, &state.commands)) ||
      state.CreateFence(device, &fenceInfo, nullptr, &state.fence))
    return "Vulkan objects could not be created.";

  state.interface = {RETRO_HW_RENDER_INTERFACE_VULKAN,
                     RETRO_HW_RENDER_INTERFACE_VULKAN_VERSION,
                     &state,
                     state.instance,
                     state.context.gpu,
                     device,
                     state.GetDeviceProcAddr,
                     getInstanceProcAddr,
                     state.context.queue,
                     state.context.queue_family_index,
                     setImage,
                     syncIndex,
                     syncIndexMask,
                     setCommandBuffers,
                     waitSyncIndex,
                     lockQueue,
                     unlockQueue,
                     setSignalSemaphore};
  return nullptr;
}

const retro_hw_render_interface *interface() {
  return state.interface.handle
             ? (const retro_hw_render_interface *)&state.interface
             : nullptr;
}

bool present(int buffer, unsigned width, unsigned height, int referenceWidth,
             const FolioRect *screens, int screenCount) {
  if (!state.image)
    return false;
  const VkImageViewCreateInfo &view = state.image->create_info;
  // The internal resolution is fixed for a session, so the targets are made
  // once, for the first frame.
  if (!state.width &&
      !createTargets(view.format, width, height, referenceWidth, screens,
                     screenCount))
    return false;
  if (width != state.width || height != state.height)
    return false;

  VkCommandBuffer commands = state.commands;
  VkCommandBufferBeginInfo begin{VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO};
  begin.flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT;
  state.BeginCommandBuffer(commands, &begin);
  VkImageSubresourceRange source{VK_IMAGE_ASPECT_COLOR_BIT,
                                 view.subresourceRange.baseMipLevel, 1,
                                 view.subresourceRange.baseArrayLayer, 1};
  VkImageSubresourceRange whole{VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, 1};
  // An image handed over in the general layout must stay in it.
  VkImageLayout layout = state.image->image_layout;
  bool moves = layout != VK_IMAGE_LAYOUT_GENERAL;
  std::vector<VkImageMemoryBarrier> barriers;
  if (moves)
    barriers.push_back(barrier(view.image, source, layout,
                               VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, 0,
                               VK_ACCESS_TRANSFER_READ_BIT));
  // Each target is overwritten whole, so its old contents are discarded.
  for (int s = 0; s < screenCount; s++)
    barriers.push_back(barrier(state.targets[buffer][s].image, whole,
                               VK_IMAGE_LAYOUT_UNDEFINED,
                               VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, 0,
                               VK_ACCESS_TRANSFER_WRITE_BIT));
  state.CmdPipelineBarrier(commands, VK_PIPELINE_STAGE_ALL_COMMANDS_BIT,
                           VK_PIPELINE_STAGE_TRANSFER_BIT, 0, 0, nullptr, 0,
                           nullptr, uint32_t(barriers.size()), barriers.data());
  for (int s = 0; s < screenCount; s++) {
    const FolioRect &r = screens[s];
    VkImageCopy copy{};
    copy.srcSubresource = {VK_IMAGE_ASPECT_COLOR_BIT, source.baseMipLevel,
                           source.baseArrayLayer, 1};
    copy.srcOffset = {int32_t(uint32_t(r.x) * width / referenceWidth),
                      int32_t(uint32_t(r.y) * width / referenceWidth), 0};
    copy.dstSubresource = {VK_IMAGE_ASPECT_COLOR_BIT, 0, 0, 1};
    copy.extent = {uint32_t(r.width) * width / referenceWidth,
                   uint32_t(r.height) * width / referenceWidth, 1};
    state.CmdCopyImage(commands, view.image,
                       moves ? VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL : layout,
                       state.targets[buffer][s].image,
                       VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, 1, &copy);
  }
  if (moves) {
    VkImageMemoryBarrier back =
        barrier(view.image, source, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
                layout, VK_ACCESS_TRANSFER_READ_BIT, 0);
    state.CmdPipelineBarrier(commands, VK_PIPELINE_STAGE_TRANSFER_BIT,
                             VK_PIPELINE_STAGE_ALL_COMMANDS_BIT, 0, 0, nullptr,
                             0, nullptr, 1, &back);
  }
  state.EndCommandBuffer(commands);

  // Command buffers the core left to the frontend go first, in one submit.
  state.coreCommands.push_back(commands);
  std::vector<VkPipelineStageFlags> stages(state.waits.size(),
                                           VK_PIPELINE_STAGE_TRANSFER_BIT);
  VkSubmitInfo submit{VK_STRUCTURE_TYPE_SUBMIT_INFO};
  submit.waitSemaphoreCount = uint32_t(state.waits.size());
  submit.pWaitSemaphores = state.waits.data();
  submit.pWaitDstStageMask = stages.data();
  submit.commandBufferCount = uint32_t(state.coreCommands.size());
  submit.pCommandBuffers = state.coreCommands.data();
  submit.signalSemaphoreCount = state.signal ? 1 : 0;
  submit.pSignalSemaphores = &state.signal;
  VkResult result;
  {
    std::lock_guard<std::mutex> guard(queueLock);
    result = state.QueueSubmit(state.context.queue, 1, &submit, state.fence);
  }
  state.waits.clear();
  state.coreCommands.clear();
  state.signal = nullptr;
  if (result)
    return false;
  // The renderer draws these textures from another thread with its own Metal
  // queue, which is not ordered against this one. Waiting here is what makes
  // the frame complete before it is published. It also means the core's one
  // output image is free again when the core draws its next frame.
  VkDevice device = state.context.device;
  if (state.WaitForFences(device, 1, &state.fence, VK_TRUE, UINT64_MAX))
    return false;
  state.ResetFences(device, 1, &state.fence);
  return true;
}

void *texture(int buffer, int screen) {
  return state.targets[buffer][screen].texture;
}

void stop() {
  if (VkDevice device = state.context.device) {
    state.DeviceWaitIdle(device);
    for (auto &buffer : state.targets)
      for (Target &target : buffer) {
        if (target.image)
          state.DestroyImage(device, target.image, nullptr);
        if (target.memory)
          state.FreeMemory(device, target.memory, nullptr);
      }
    if (state.fence)
      state.DestroyFence(device, state.fence, nullptr);
    if (state.pool)
      state.DestroyCommandPool(device, state.pool, nullptr);
    if (state.negotiation->destroy_device)
      state.negotiation->destroy_device();
    state.DestroyDevice(device, nullptr);
  }
  if (state.instance && state.DestroyInstance)
    state.DestroyInstance(state.instance, nullptr);
  state = {};
}

} // namespace vulkan
