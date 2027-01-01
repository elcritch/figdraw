import std/unittest

import figdraw/commons

when UseVulkanBackend:
  import figdraw/vulkan/vk14_compat
  import figdraw/vulkan/vulkan_context
  import figdraw/vulkan/vulkan_utils

  suite "vulkan text runtime toggles":
    test "vulkan context stores the LCD setting":
      var ctx = VulkanContext()

      check ctx.textLcdFilteringEnabled() == false

      ctx.setTextLcdFilteringEnabled(true)

      check ctx.textLcdFilteringEnabled() == true

    test "zero surface extent uses requested window size":
      let capabilities = VkSurfaceCapabilitiesKHR(
        currentExtent: newVkExtent2D(width = 0, height = 0),
        minImageExtent: newVkExtent2D(width = 1, height = 1),
        maxImageExtent: newVkExtent2D(width = 4096, height = 4096),
      )

      let extent = chooseSwapExtent(capabilities, 800, 600)

      check extent.width == 800
      check extent.height == 600

    test "swapchain profile can be selected before runtime initialization":
      let ctx = VulkanContext()

      check ctx.swapchainProfile() == vspAuto
      ctx.setSwapchainProfile(vspCompatibility)

      check ctx.swapchainProfile() == vspCompatibility
      check ctx.activeSwapchainProfile() == vspCompatibility
else:
  suite "vulkan text runtime toggles":
    test "vulkan backend not enabled":
      check true
