#pragma once

#include <cstdint>
#include <string_view>
#include <ABIBridge/Inspection.hpp>

namespace abi_bridge {

/// The name of the native ABIBridgeCore module.
inline constexpr std::string_view package_name = "ABIBridgeCore";

} // namespace abi_bridge

#include <ABIBridge/NativeInvocation.hpp>

#include <ABIBridge/ObjectiveCHooks.hpp>
#include <ABIBridge/ImportedHooks.hpp>
#include <ABIBridge/ImportedHookMonitoring.hpp>

#include <ABIBridge/VirtualHooks.hpp>
