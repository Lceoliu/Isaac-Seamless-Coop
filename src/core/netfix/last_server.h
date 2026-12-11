#pragma once
#include <optional>
#include <string>
#include <string_view>

// netfix switch `ui` (outer docs/DESIGN_UI.md section 4.1): the one server this player joined last,
// for the "Continue: <name or address>" row of the online page. One record in our own file
// <game>/isaac-lan/netfix-last-server.txt, two lines "address=..." and "name=...". It holds an
// address and a display name only, never a credential. Pure: tests/netfix/core_test.cpp
// (netfix.last-server); src/netfix/lua_binding.cpp reads and writes the file.
namespace isaac::netfix::last_server {
inline constexpr std::size_t maxAddress = 261; // a 253-byte host name, brackets, ':' and a port
inline constexpr std::size_t maxName = 64;     // bytes of UTF-8 (the server's announced name)
inline constexpr std::size_t maxFile = 1024;

struct Record {
    std::string address; // "host:port" or "[v6]:port" (bridge core/endpoint.lua format)
    std::string name;    // may be empty: the row then shows the address
    bool operator==(const Record&) const = default;
};

// An address the join command can take: host (letters, digits, '.', '-') or a bracketed IPv6
// literal, then ':' and a port 1-65535.
inline bool validAddress(std::string_view value) {
    if (value.empty() || value.size() > maxAddress)
        return false;
    const auto colon = value.rfind(':');
    if (colon == value.npos || colon == 0 || colon + 1 == value.size() || value.size() - colon > 6)
        return false;
    unsigned port = 0;
    for (const char c : value.substr(colon + 1)) {
        if (c < '0' || c > '9')
            return false;
        port = port * 10 + static_cast<unsigned>(c - '0');
    }
    if (port < 1 || port > 65535)
        return false;
    auto host = value.substr(0, colon);
    if (host.front() == '[') {
        if (host.size() < 3 || host.back() != ']')
            return false;
        for (const char c : host.substr(1, host.size() - 2))
            if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F') ||
                  c == ':' || c == '.' || c == '%'))
                return false;
        return true;
    }
    for (const char c : host)
        if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
              c == '.' || c == '-'))
            return false;
    return true;
}

// A display name: at most maxName bytes, no control characters (the line format needs no '\n').
inline bool validName(std::string_view value) {
    if (value.size() > maxName)
        return false;
    for (const char c : value)
        if (static_cast<unsigned char>(c) < 0x20 || c == 0x7f)
            return false;
    return true;
}

inline bool valid(const Record& record) {
    return validAddress(record.address) && validName(record.name);
}

inline std::string format(const Record& record) {
    return "address=" + record.address + "\nname=" + record.name + "\n";
}

// The record in a file's text, or nothing when the address is missing or invalid. Unknown keys are
// ignored; an invalid name is dropped (the row then shows the address).
inline std::optional<Record> parse(std::string_view text) {
    if (text.size() > maxFile)
        return {};
    if (text.starts_with("\xef\xbb\xbf"))
        text.remove_prefix(3);
    Record record;
    while (!text.empty()) {
        const auto end = text.find('\n');
        auto line = text.substr(0, end);
        text = end == text.npos ? std::string_view{} : text.substr(end + 1);
        if (!line.empty() && line.back() == '\r')
            line.remove_suffix(1);
        const auto equals = line.find('=');
        if (equals == line.npos)
            continue;
        const auto key = line.substr(0, equals), value = line.substr(equals + 1);
        if (key == "address")
            record.address = std::string(value);
        else if (key == "name")
            record.name = std::string(value);
    }
    if (!validAddress(record.address))
        return {};
    if (!validName(record.name))
        record.name.clear();
    return record;
}
} // namespace isaac::netfix::last_server
