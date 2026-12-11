#pragma once
#include <cstdint>

// Switch steam_invites (core/netfix/steam_invites.h): the game's own Online Play never sees a Steam
// join request for an Isaac LAN room.
//
// How: four imports of the game's executable are replaced before its entry point runs (seam S95 in
// app/bootstrap.cpp; engine/imports.h, the same import-table replacement upstream uses for its own
// imports there). Only the game's calls go through them; Isaac LAN's own Steam code binds
// steam_api.dll by GetProcAddress (net/steam_api.cpp) and is untouched.
//
//   SteamAPI_RegisterCallback / SteamAPI_UnregisterCallback   the game's subscription to 333 and
//   337
//       is made with a stand-in object of ours (Steamworks SDK CCallbackBase ABI, net/steam_api.h);
//       its registration flags are mirrored onto the game's object so the game unregisters it as
//       before. Every other callback is registered unchanged.
//   SteamAPI_RunCallbacks   after Steam's own dispatch: judge and release the held requests.
//   __p___argc / __p___argv (UCRT)   the game's command line without "+connect_lobby <lobby>"; that
//       lobby is held like an invite and, when it is not ours, handed to the game as one (333).
//
// Limits: the game's requests are judged by lobby metadata only (Steam's LobbyDataUpdate_t, at most
// core holdLimitMs); a lobby that never answers goes to the game. If any of the three Steam imports
// is missing (another game build), nothing is replaced and the game behaves as without the switch;
// the command line is filtered only when the Steam part is in place.
namespace isaac::netfix::steam_invites {
// Seam S95: before the game's entry point. Reads netfix.ini (switch steam_invites) itself.
void install(std::uintptr_t image);
// Lab profile only (native.netfix.lab_steam): this account's SteamID64 (0 when Steam is not bound),
// and an invite of one account to the room entered last (ISteamMatchmaking::InviteUserToLobby).
std::uint64_t labSelf();
bool labInvite(std::uint64_t account);
} // namespace isaac::netfix::steam_invites
