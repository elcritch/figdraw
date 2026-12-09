## External Vulkan images backed by a single linear DMA-BUF plane.

import std/posix
import ./[vulkan_dispatch, vulkan_resources, vulkan_utils]

type
  DmabufDescriptor* = object
    ## A single-plane, premultiplied RGBA image described for a DMA-BUF consumer.
    fd*: cint
    width*, height*: uint32
    fourcc*: uint32
    modifier*: uint64
    stride*, offset*: uint32

  DmabufLease = ref object
    held: bool

  DmabufFrameObj = object
    info: DmabufDescriptor
    lease: DmabufLease

  DmabufFrame* = ref DmabufFrameObj
    ## Owns an exported file descriptor and reserves its render buffer.
    ## Keep it alive until the consumer finishes reading the frame. Use and
    ## release it on the Vulkan context's thread.

  DmabufUnavailableError* = object of CatchableError
  DmabufBusyError* = object of CatchableError

  DmabufImage* = object
    image*: VulkanImage
    foreignOwned*: bool
    info: DmabufDescriptor
    lease: DmabufLease

proc release(frame: var DmabufFrameObj) {.raises: [].} =
  if frame.lease != nil:
    discard posix.close(frame.info.fd)
    frame.lease.held = false
    frame.lease = nil

proc `=destroy`(frame: var DmabufFrameObj) =
  frame.release()

proc close*(frame: DmabufFrame) {.raises: [].} =
  ## Releases the buffer for reuse. Call after the consumer has finished with
  ## the image and any descriptors it obtained from this frame.
  if frame != nil:
    frame[].release()

proc descriptor*(frame: DmabufFrame): DmabufDescriptor =
  ## The file descriptor is borrowed until this frame is closed or destroyed.
  if frame == nil or frame.lease == nil:
    raise newException(ValueError, "DMA-BUF frame has been released")
  frame.info

const
  DmabufFormat* = VK_FORMAT_R8G8B8A8_UNORM
  DrmFormatAbgr8888 = 0x34324241'u32 # fourcc('A', 'B', '2', '4')
  DrmModifierLinear = 0'u64
  DmabufUsage = VkImageUsageFlags(
    VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT or VK_IMAGE_USAGE_TRANSFER_SRC_BIT
  )
  DmabufHandleType =
    VkExternalMemoryHandleTypeFlagBits(VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT)

proc dmabufDeviceExtensions*(apiVersion: uint32): seq[string] =
  result = @[
    "VK_KHR_external_memory_fd", "VK_EXT_external_memory_dma_buf",
    "VK_EXT_image_drm_format_modifier", "VK_EXT_queue_family_foreign",
  ]
  if apiVersion < VK_API_VERSION_1_2:
    result.add("VK_KHR_image_format_list")

proc dmabufImageLimits*(
    vk: VulkanDispatch, device: VkPhysicalDevice, instanceApiVersion: uint32
): VkExtent3D =
  let deviceProps = vk.getPhysicalDeviceProperties(device)
  let apiVersion = min(instanceApiVersion, deviceProps.apiVersion)
  if apiVersion < VK_API_VERSION_1_1 or
      vk.vkGetPhysicalDeviceImageFormatProperties2 == nil or
      not checkDeviceExtensionSupport(vk, device, dmabufDeviceExtensions(apiVersion)):
    return
  var modifier = VkPhysicalDeviceImageDrmFormatModifierInfoEXT(
    sType: VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_IMAGE_DRM_FORMAT_MODIFIER_INFO_EXT,
    drmFormatModifier: DrmModifierLinear,
    sharingMode: VK_SHARING_MODE_EXCLUSIVE,
  )
  var external = VkPhysicalDeviceExternalImageFormatInfo(
    sType: VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_EXTERNAL_IMAGE_FORMAT_INFO,
    pNext: modifier.addr,
    handleType: DmabufHandleType,
  )
  let query = VkPhysicalDeviceImageFormatInfo2(
    sType: VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_IMAGE_FORMAT_INFO_2,
    pNext: external.addr,
    format: DmabufFormat,
    `type`: VK_IMAGE_TYPE_2D,
    tiling: VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT,
    usage: DmabufUsage,
  )
  var memory = VkExternalImageFormatProperties(
    sType: VK_STRUCTURE_TYPE_EXTERNAL_IMAGE_FORMAT_PROPERTIES
  )
  var props = VkImageFormatProperties2(
    sType: VK_STRUCTURE_TYPE_IMAGE_FORMAT_PROPERTIES_2, pNext: memory.addr
  )
  if vk.vkGetPhysicalDeviceImageFormatProperties2(device, query.addr, props.addr) ==
      VkSuccess and
      (
        uint32(memory.externalMemoryProperties.externalMemoryFeatures) and
        VK_EXTERNAL_MEMORY_FEATURE_EXPORTABLE_BIT
      ) != 0:
    result = props.imageFormatProperties.maxExtent
    result.width = min(result.width, deviceProps.limits.maxFramebufferWidth)
    result.height = min(result.height, deviceProps.limits.maxFramebufferHeight)

proc newDmabufImage*(
    vk: VulkanDispatch,
    device: VkDevice,
    physicalDevice: VkPhysicalDevice,
    extent: VkExtent2D,
): DmabufImage =
  var modifier = DrmModifierLinear
  var modifiers = VkImageDrmFormatModifierListCreateInfoEXT(
    sType: VK_STRUCTURE_TYPE_IMAGE_DRM_FORMAT_MODIFIER_LIST_CREATE_INFO_EXT,
    drmFormatModifierCount: 1,
    pDrmFormatModifiers: modifier.addr,
  )
  var external = VkExternalMemoryImageCreateInfo(
    sType: VK_STRUCTURE_TYPE_EXTERNAL_MEMORY_IMAGE_CREATE_INFO,
    pNext: modifiers.addr,
    handleTypes: VkExternalMemoryHandleTypeFlags(DmabufHandleType),
  )
  let imageInfo = newVkImageCreateInfo(
    pNext = external.addr,
    imageType = VK_IMAGE_TYPE_2D,
    format = DmabufFormat,
    extent = newVkExtent3D(width = extent.width, height = extent.height, depth = 1),
    mipLevels = 1,
    arrayLayers = 1,
    samples = VK_SAMPLE_COUNT_1_BIT,
    tiling = VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT,
    usage = DmabufUsage,
    sharingMode = VK_SHARING_MODE_EXCLUSIVE,
    queueFamilyIndices = [],
    initialLayout = VK_IMAGE_LAYOUT_UNDEFINED,
  )
  let image = newVulkanImage(vk, device)
  checkVkResult vk.vkCreateImage(device, imageInfo.addr, nil, image.handle.addr)

  var requirements: VkMemoryRequirements
  vk.vkGetImageMemoryRequirements(device, image.handle, requirements.addr)
  var dedicated = VkMemoryDedicatedAllocateInfo(
    sType: VK_STRUCTURE_TYPE_MEMORY_DEDICATED_ALLOCATE_INFO, image: image.handle
  )
  var exportInfo = VkExportMemoryAllocateInfo(
    sType: VK_STRUCTURE_TYPE_EXPORT_MEMORY_ALLOCATE_INFO,
    pNext: dedicated.addr,
    handleTypes: VkExternalMemoryHandleTypeFlags(DmabufHandleType),
  )
  let allocInfo = newVkMemoryAllocateInfo(
    pNext = exportInfo.addr,
    allocationSize = requirements.size,
    memoryTypeIndex = findMemoryType(
      vk,
      physicalDevice,
      requirements.memoryTypeBits,
      VkMemoryPropertyFlags(VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT),
    ),
  )
  checkVkResult vk.vkAllocateMemory(device, allocInfo.addr, nil, image.allocation.addr)
  checkVkResult vk.vkBindImageMemory(
    device, image.handle, image.allocation, 0.VkDeviceSize
  )

  let plane = VkImageSubresource(
    aspectMask: VkImageAspectFlags(VK_IMAGE_ASPECT_MEMORY_PLANE_0_BIT_EXT)
  )
  var layout: VkSubresourceLayout
  vk.vkGetImageSubresourceLayout(device, image.handle, plane.addr, layout.addr)
  if uint64(layout.rowPitch) > high(uint32).uint64 or
      uint64(layout.offset) > high(uint32).uint64:
    raise newException(DmabufUnavailableError, "DMA-BUF plane layout exceeds 32 bits")

  result = DmabufImage(
    image: image,
    lease: DmabufLease(),
    info: DmabufDescriptor(
      width: extent.width,
      height: extent.height,
      fourcc: DrmFormatAbgr8888,
      modifier: DrmModifierLinear,
      stride: uint32(layout.rowPitch),
      offset: uint32(layout.offset),
    ),
  )

func held*(image: DmabufImage): bool {.inline.} =
  image.lease != nil and image.lease.held

proc exportFrame*(
    vk: VulkanDispatch, device: VkDevice, image: DmabufImage
): DmabufFrame =
  let info = VkMemoryGetFdInfoKHR(
    sType: VK_STRUCTURE_TYPE_MEMORY_GET_FD_INFO_KHR,
    memory: image.image.allocation,
    handleType: DmabufHandleType,
  )
  result = DmabufFrame(info: image.info)
  checkVkResult vk.vkGetMemoryFdKHR(device, info.addr, result.info.fd.addr)
  result.lease = image.lease
  result.lease.held = true
