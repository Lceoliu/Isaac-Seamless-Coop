#include "net/roomcode_route.h"
#include <windows.h>
#include <stdexcept>
extern "C" {
uintptr_t RCStart(const char*, int, uintptr_t);
void RCStop(uintptr_t);
int RCRead(uintptr_t, unsigned char*, unsigned char*, int);
int RCSend(uintptr_t, unsigned char, const unsigned char*, int);
int RCStatus(uintptr_t, char*, int, unsigned char*);
void RCStats(uintptr_t, char*, int);
void RCLabDrop(uintptr_t, unsigned char, int);
}
namespace isaac::lan {
namespace {
class Room final : public RoomCodeRoute, public std::enable_shared_from_this<Room> {
    HANDLE ready = CreateEventW(nullptr, FALSE, FALSE, nullptr);
    uintptr_t handle;
    int status(char* s, int n, unsigned char& slot) const {
        return RCStatus(handle, s, n, &slot);
    }

  public:
    Room(const std::string& code, bool privacy)
        : handle(ready ? RCStart(code.c_str(), privacy, reinterpret_cast<uintptr_t>(ready)) : 0) {
        if (!handle) {
            if (ready)
                CloseHandle(ready);
            throw std::runtime_error("Could not open room-code transport");
        }
    }
    ~Room() override {
        RCStop(handle);
        CloseHandle(ready);
    }
    bool steamIdentity() const override {
        return false;
    }
    uintptr_t readableEvent() const override {
        return reinterpret_cast<uintptr_t>(ready);
    }
    State state() override {
        unsigned char id;
        char s[1];
        int v = status(s, 1, id);
        return v < 0 ? State::closed : v == 0 ? State::connecting : State::connected;
    }
    std::uint64_t localAccount() const override {
        unsigned char id;
        char s[1];
        status(s, 1, id);
        return id;
    }
    std::uint64_t hostAccount() const override {
        return 1;
    }
    std::string label() const override {
        unsigned char id;
        char s[384];
        status(s, sizeof(s), id);
        return s;
    }
    std::string connectionError() const override {
        return "Room code: " + label();
    }
    std::string measurements() const override {
        char b[2048];
        RCStats(handle, b, sizeof(b));
        return b;
    }
    void dropDirectForLab(unsigned id, bool b) override {
        RCLabDrop(handle, id, b);
    }
    std::shared_ptr<DatagramRoute> reconnect() override {
        return shared_from_this();
    }
    int send(std::uint64_t dest, std::span<const std::uint8_t> bytes) override {
        return RCSend(handle, static_cast<unsigned char>(dest), bytes.data(),
                      static_cast<int>(bytes.size()));
    }
    int receive(std::uint64_t& source, std::span<std::uint8_t> bytes) override {
        unsigned char id = 0;
        auto n = RCRead(handle, &id, bytes.data(), static_cast<int>(bytes.size()));
        source = id;
        return n;
    }
};
} // namespace
std::shared_ptr<RoomCodeRoute> openRoomCode(const std::string& code, bool privacy) {
    return std::make_shared<Room>(code, privacy);
}
} // namespace isaac::lan
