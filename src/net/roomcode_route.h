#pragma once
#include "net/datagram_route.h"
namespace isaac::lan {
class RoomCodeRoute : public DatagramRoute {
  public:
    virtual std::string label() const = 0;
    virtual std::string measurements() const = 0;
    virtual void dropDirectForLab(unsigned slot, bool block) = 0;
};
std::shared_ptr<RoomCodeRoute> openRoomCode(const std::string& code, bool relayOnly);
} // namespace isaac::lan
