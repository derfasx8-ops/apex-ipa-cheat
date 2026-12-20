#pragma once
#include <cstdint>
#include <string>
#include <vector>

namespace UE4 {

struct FVector { float X, Y, Z; };
struct FRotator { float Pitch, Yaw, Roll; };
struct FVector2D { float X, Y; };

struct FMinimalViewInfo {
    FVector Location;   // 0x00
    FRotator Rotation;  // 0x0C
    float FOV;          // 0x18
};

struct PlayerInfo {
    uintptr_t pawn;
    uintptr_t rootComponent;
    FVector feet;
    float height;
    int32_t teamId;
    bool isTeammate;
    float distance;
    std::string name;
};

struct CameraData {
    FVector location;
    FRotator rotation;
    float fov;
    bool valid;
};

// ---------- init ----------
bool Initialize();          // resuelve base + arrays; true cuando el mundo esta listo
bool IsReady();
const char* Status();       // texto de estado para el menu

// ---------- datos por frame ----------
CameraData GetCamera();
std::vector<PlayerInfo> GetPlayers();
bool WorldToScreen(const FVector& world, FVector2D& out, const CameraData& cam, int screenW, int screenH);

} // namespace UE4
