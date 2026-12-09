## Instance API versions tried by both Vulkan binding implementations.

const
  vulkanVersion1_0* = 1'u32 shl 22
  vulkanVersion1_1* = vulkanVersion1_0 or (1'u32 shl 12)

  vulkanVersion1_2* = vulkanVersion1_0 or (2'u32 shl 12)

iterator instanceVersionAttempts*(
    loaderVersion: uint32, preferVulkan12 = false
): uint32 =
  if preferVulkan12 and loaderVersion >= vulkanVersion1_2:
    yield vulkanVersion1_2
  if loaderVersion >= vulkanVersion1_1:
    yield vulkanVersion1_1
  yield vulkanVersion1_0
