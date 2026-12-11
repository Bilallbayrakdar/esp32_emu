#pragma once

#include <cstdint>
#include <functional>
#include <string>

namespace sim_bridge {

// Returns true if CROSSPOINT_SIM_BRIDGE_PORT is set and listener is active.
bool active();

// Push an ARGB8888 physical framebuffer (physW x physH) rotated by
// GfxRenderer::Orientation (0=Portrait, 1=LandscapeCW, 2=PortraitInv, 3=LandscapeCCW).
void pushFrame(const uint32_t *argb, int physW, int physH, int orientation);

// Accept pending connections and invoke cb(line) for each received newline command.
void pollCommands(const std::function<void(const std::string &)> &cb);

} // namespace sim_bridge
