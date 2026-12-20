#include "ue4.h"
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <cstring>
#include <cmath>
#include <unordered_map>
#include <mach/mach.h>
#include <math.h>

// ============================================================================
// OFFSETS — localizados en AClient v1.3.672.547 (arm64, vaddr base 0x100000000)
// ============================================================================
namespace UE4 {
namespace {

// Direcciones virtuales ESTATICAS dentro de la imagen (se les suma el slide).
constexpr uintptr_t VA_GUObjectArray = 0x108991068; // FUObjectArray global
constexpr uintptr_t VA_FNamePool     = 0x108850040; // FNamePool global

// Layout FUObjectArray / TUObjectArray / FUObjectItem / UObject (UE4.23+ iOS)
constexpr int OFF_ObjObjects   = 0x18;  // TUObjectArray dentro de FUObjectArray
constexpr int OFF_TU_Objects   = 0x00;  // FUObjectItem** chunks
constexpr int OFF_TU_NumElem   = 0x14;  // int32 NumElements
constexpr int OFF_TU_NumChunks = 0x18;  // int32 NumChunks
constexpr int OBJ_CHUNK_ITEMS  = 64 * 1024;
constexpr int FUOBJECTITEM_SZ  = 0x18;

// UObject
constexpr int OFF_Class  = 0x10; // UClass*
constexpr int OFF_Name   = 0x18; // FName (ComparisonIndex u32 @ +0)
constexpr int OFF_Outer  = 0x20; // UObject*

// UStruct / UField / FField / FProperty (reflection)
constexpr int OFF_SuperStruct   = 0x40;
constexpr int OFF_Children      = 0x48;
constexpr int OFF_ChildProps    = 0x50; // FField* ChildrenProperties
constexpr int OFF_FF_Next       = 0x20;
constexpr int OFF_FF_Name       = 0x28; // FName
constexpr int OFF_FP_Offset     = 0x4C; // FProperty::Offset_Internal
constexpr int OFF_FP_ElementSz  = 0x38;

// FNamePool (se autodetecta, fallback 0xD0)
int g_namePoolBlocksOff = -1;

// ---------------------------------------------------------------------------
// Helpers de memoria (proceso propio -> lectura directa)
// ---------------------------------------------------------------------------
static inline bool IsValidPtr(uintptr_t p) {
    return p > 0x100000000ULL && p < 0x800000000ULL;
}
static inline uintptr_t Ptr(uintptr_t addr) { return *reinterpret_cast<uintptr_t*>(addr); }
static inline uint32_t U32(uintptr_t addr)  { return *reinterpret_cast<uint32_t*>(addr); }
static inline int32_t  I32(uintptr_t addr)  { return *reinterpret_cast<int32_t*>(addr); }
static inline float    F32(uintptr_t addr)  { return *reinterpret_cast<float*>(addr); }

template<typename T>
static inline T Read(uintptr_t addr) { return *reinterpret_cast<T*>(addr); }

static uintptr_t g_slide = 0;
static uintptr_t g_base  = 0;

// ---------------------------------------------------------------------------
// FNamePool -> string
// ---------------------------------------------------------------------------
struct FNameEntryInfo { int len; bool wide; const char* str; };

static bool DecodeNameEntry(uintptr_t entry, char* out, int maxLen) {
    if (!IsValidPtr(entry)) return false;
    uint16_t header = *reinterpret_cast<uint16_t*>(entry);
    int len = header >> 6;
    bool wide = header & 1;
    if (len <= 0 || len > 1023) return false;
    const char* s = reinterpret_cast<const char*>(entry + 2);
    if (!wide) {
        if (len >= maxLen) len = maxLen - 1;
        memcpy(out, s, len); out[len] = 0;
        return true;
    }
    // wide (UTF-16) -> ASCII best effort
    const uint16_t* w = reinterpret_cast<const uint16_t*>(entry + 2);
    int n = len < maxLen - 1 ? len : maxLen - 1;
    for (int i = 0; i < n; i++) out[i] = (w[i] < 128) ? (char)w[i] : '?';
    out[n] = 0;
    return true;
}

// entry = Blocks[id>>16] + (id&0xffff)*stride ; stride = 2 (alineacion FNameEntry)
static bool PoolGetName(uint32_t id, char* out, int maxLen) {
    if (g_namePoolBlocksOff < 0 || id == 0) { if(out) out[0]=0; return false; }
    uintptr_t pool = VA_FNamePool + g_slide;
    uint32_t blockIdx = id >> 16;
    uint32_t offIdx   = id & 0xFFFF;
    uintptr_t chunk = Ptr(pool + g_namePoolBlocksOff + blockIdx * sizeof(uintptr_t));
    if (!IsValidPtr(chunk)) return false;
    uintptr_t entry = chunk + (uintptr_t)offIdx * 2;
    return DecodeNameEntry(entry, out, maxLen);
}

static std::string FNameToString(uint32_t compIdx, uint32_t number) {
    char buf[256];
    if (!PoolGetName(compIdx, buf, sizeof(buf))) return "";
    if (number > 0) { strncat(buf, "_", sizeof(buf)-strlen(buf)-1); char nb[16]; snprintf(nb,sizeof(nb),"%u",number); strncat(buf,nb,sizeof(buf)-strlen(buf)-1); }
    return buf;
}

static std::string ObjectName(uintptr_t obj) {
    if (!IsValidPtr(obj)) return "";
    uint32_t compIdx = U32(obj + OFF_Name);
    uint32_t number  = U32(obj + OFF_Name + 4);
    return FNameToString(compIdx, number);
}

static std::string ObjectClassName(uintptr_t obj) {
    if (!IsValidPtr(obj)) return "";
    return ObjectName(Ptr(obj + OFF_Class));
}

// Autodeteccion del offset de Blocks[] dentro de FNamePool:
// busca un puntero cuyo bloque decodifique la entrada 0 como "None".
static bool DetectNamePoolBlocks() {
    uintptr_t pool = VA_FNamePool + g_slide;
    for (int off = 0x08; off <= 0x200; off += 8) {
        uintptr_t chunk = Ptr(pool + off);
        if (!IsValidPtr(chunk)) continue;
        // entrada 0 debe ser "None" (header len=4)
        uint16_t header = *reinterpret_cast<uint16_t*>(chunk);
        int len = header >> 6;
        if (len == 4 && !(header & 1)) {
            if (memcmp(reinterpret_cast<void*>(chunk + 2), "None", 4) == 0) {
                g_namePoolBlocksOff = off;
                return true;
            }
        }
    }
    // fallback conocido iOS UE4
    g_namePoolBlocksOff = 0xD0;
    return true;
}

// ---------------------------------------------------------------------------
// GUObjectArray
// ---------------------------------------------------------------------------
static uintptr_t g_objObjects = 0;   // TUObjectArray*
static int       g_numElements = 0;
static int       g_numChunks   = 0;
static uintptr_t* g_chunks     = nullptr; // FUObjectItem** chunks

static bool ValidateObjectArray(uintptr_t tu) {
    uintptr_t objs = Ptr(tu + OFF_TU_Objects);
    int num = I32(tu + OFF_TU_NumElem);
    int nch = I32(tu + OFF_TU_NumChunks);
    if (!IsValidPtr(objs) || num < 1000 || num > 8000000 || nch < 1 || nch > 512) return false;
    // primer chunk valido y primer item con objeto valido
    uintptr_t chunk0 = Ptr(objs);
    if (!IsValidPtr(chunk0)) return false;
    uintptr_t obj0 = Ptr(chunk0); // FUObjectItem.Object
    if (!IsValidPtr(obj0)) return false;
    // el objeto debe tener class/name validos
    uintptr_t cls = Ptr(obj0 + OFF_Class);
    if (!IsValidPtr(cls)) return false;
    return true;
}

static bool DetectObjectArray() {
    uintptr_t gua = VA_GUObjectArray + g_slide;
    // layout esperado: TUObjectArray en +0x18 ; probar ventana por si cambio
    for (int off = 0x10; off <= 0x40; off += 8) {
        uintptr_t tu = gua + off;
        if (ValidateObjectArray(tu)) {
            g_objObjects = tu;
            g_chunks    = reinterpret_cast<uintptr_t*>(Ptr(tu + OFF_TU_Objects));
            g_numElements = I32(tu + OFF_TU_NumElem);
            g_numChunks   = I32(tu + OFF_TU_NumChunks);
            return true;
        }
    }
    return false;
}

static inline uintptr_t GetObjectPtr(int32_t index) {
    if (index < 0 || index >= g_numElements) return 0;
    int chunkIdx = index / OBJ_CHUNK_ITEMS;
    int within   = index % OBJ_CHUNK_ITEMS;
    if (chunkIdx >= g_numChunks) return 0;
    uintptr_t chunk = g_chunks[chunkIdx];
    if (!IsValidPtr(chunk)) return 0;
    // FUObjectItem: Object@0
    return Ptr(chunk + (uintptr_t)within * FUOBJECTITEM_SZ);
}

// ---------------------------------------------------------------------------
// Reflection: resolver offset de propiedad por nombre (inmune a drift de version)
// ---------------------------------------------------------------------------
static std::unordered_map<std::string,int> g_offsetCache;

static bool ClassInheritsFrom(uintptr_t cls, const char* targetName) {
    // sube SuperStruct comparando nombres
    uintptr_t cur = cls;
    for (int depth = 0; depth < 64 && IsValidPtr(cur); depth++) {
        if (ObjectName(cur) == targetName) return true;
        cur = Ptr(cur + OFF_SuperStruct);
    }
    return false;
}

// Busca propiedad 'propName' en la cadena ChildProperties de 'cls' y sus padres.
static int ResolveOffset(uintptr_t cls, const char* propName) {
    for (uintptr_t cur = cls; IsValidPtr(cur); cur = Ptr(cur + OFF_SuperStruct)) {
        uintptr_t field = Ptr(cur + OFF_ChildProps);
        int guard = 0;
        while (IsValidPtr(field) && guard++ < 4096) {
            // FField::NamePrivate @0x28 es FName
            uint32_t compIdx = U32(field + OFF_FF_Name);
            uint32_t number  = U32(field + OFF_FF_Name + 4);
            std::string fname = FNameToString(compIdx, number);
            if (fname == propName) {
                int off = I32(field + OFF_FP_Offset);
                int esz = I32(field + OFF_FP_ElementSz);
                if (off > 0 && off < 0x8000 && esz > 0 && esz < 0x10000)
                    return off;
                return -1;
            }
            field = Ptr(field + OFF_FF_Next);
        }
    }
    return -1;
}

static uintptr_t FindClass(const char* name) {
    for (int32_t i = 0; i < g_numElements; i++) {
        uintptr_t obj = GetObjectPtr(i);
        if (!IsValidPtr(obj)) continue;
        uintptr_t cls = Ptr(obj + OFF_Class);
        if (!IsValidPtr(cls)) continue;
        if (ObjectName(cls) == name) {
            // debe ser una UClass (su clase se llama "Class")
            if (ObjectClassName(cls) == "Class") return cls;
        }
    }
    return 0;
}

static int GetOffset(const char* className, const char* propName, int fallback) {
    std::string key = std::string(className) + "." + propName;
    auto it = g_offsetCache.find(key);
    if (it != g_offsetCache.end()) return it->second;

    int result = -1;
    uintptr_t cls = FindClass(className);
    if (cls) result = ResolveOffset(cls, propName);
    if (result < 0) result = fallback;
    g_offsetCache[key] = result;
    return result;
}

// ===========================================================================
// OFFSETS DE JUEGO (fallbacks del SDK 1.2.886; se refinas via reflection)
// ===========================================================================
struct GameOffsets {
    // UWorld
    int World_OwningGameInstance = 0x3A8;
    int World_PersistentLevel    = 0x30;
    int World_GameState          = 0x358;
    int World_Levels             = 0x370;
    // ULevel
    int Level_Actors             = 0x28; // via ActorCluster? fallback
    // UGameInstance
    int GI_LocalPlayers          = 0x38;
    // ULocalPlayer
    int LP_PlayerController      = -1;   // resolver; fallback abajo
    int LP_ViewportClient        = 0x70;
    // APlayerController (hereda AController->AActor)
    int PC_PlayerCameraManager   = 0x350;
    int PC_AcknowledgedPawn      = 0x338;
    int PC_PlayerState           = 0x270; // AController::PlayerState
    int PC_ControlRotation       = 0x2D0; // AController::ControlRotation
    int PC_bIsLocalPC            = 0x64C;
    // APlayerCameraManager
    int PCM_CameraCachePrivate   = 0x1E20;
    // FCameraCacheEntry.POV = +0x10 ; FMinimalViewInfo: Loc 0, Rot 0xC, FOV 0x18
    // AGameStateBase
    int GS_PlayerArray           = 0x280;
    // APlayerState
    int PS_PawnPrivate           = 0x2C8;
    int PS_PlayerNamePrivate     = 0x2E8;
    // ApexPlayerState
    int APS_TeamID               = 0x37C;
    // AActor
    int Actor_RootComponent      = 0x178;
    // APawn
    int Pawn_PlayerState         = 0x288;
    // ACharacter
    int Char_Mesh                = 0x2C8;
    int Char_CapsuleComponent    = 0x2D8;
    // USceneComponent
    int SC_RelativeLocation      = 0x170;
    // UCapsuleComponent
    int Cap_HalfHeight           = 0x578;
    int Cap_Radius               = 0x57C;
} g_off;

static bool g_offsetsResolved = false;

static void ResolveGameOffsets() {
    if (g_offsetsResolved) return;
    g_off.World_OwningGameInstance = GetOffset("World", "OwningGameInstance", 0x3A8);
    g_off.World_PersistentLevel    = GetOffset("World", "PersistentLevel", 0x30);
    g_off.World_GameState          = GetOffset("World", "GameState", 0x358);
    g_off.GI_LocalPlayers          = GetOffset("GameInstance", "LocalPlayers", 0x38);
    g_off.LP_PlayerController      = GetOffset("LocalPlayer", "PlayerController", 0x30);
    g_off.PC_PlayerCameraManager   = GetOffset("PlayerController", "PlayerCameraManager", 0x350);
    g_off.PC_AcknowledgedPawn      = GetOffset("PlayerController", "AcknowledgedPawn", 0x338);
    g_off.PC_PlayerState           = GetOffset("Controller", "PlayerState", 0x270);
    g_off.PC_ControlRotation       = GetOffset("Controller", "ControlRotation", 0x2D0);
    g_off.PC_bIsLocalPC            = GetOffset("PlayerController", "bIsLocalPlayerController", 0x64C);
    g_off.GS_PlayerArray           = GetOffset("GameStateBase", "PlayerArray", 0x280);
    g_off.PS_PawnPrivate           = GetOffset("PlayerState", "PawnPrivate", 0x2C8);
    g_off.PS_PlayerNamePrivate     = GetOffset("PlayerState", "PlayerNamePrivate", 0x2E8);
    g_off.APS_TeamID               = GetOffset("ApexPlayerState", "TeamID", 0x37C);
    g_off.Actor_RootComponent      = GetOffset("Actor", "RootComponent", 0x178);
    g_off.Pawn_PlayerState         = GetOffset("Pawn", "PlayerState", 0x288);
    g_off.Char_Mesh                = GetOffset("Character", "Mesh", 0x2C8);
    g_off.Char_CapsuleComponent    = GetOffset("Character", "CapsuleComponent", 0x2D8);
    g_off.SC_RelativeLocation      = GetOffset("SceneComponent", "RelativeLocation", 0x170);
    g_off.Cap_HalfHeight           = GetOffset("CapsuleComponent", "CapsuleHalfHeight", 0x578);
    g_off.Cap_Radius               = GetOffset("CapsuleComponent", "CapsuleRadius", 0x57C);
    g_offsetsResolved = true;
}

// PCM_CameraCachePrivate no es UPROPERTY -> offset fijo del SDK
constexpr int OFF_PCM_CameraCachePrivate = 0x1E20;
constexpr int OFF_CameraCache_POV        = 0x10;

// ===========================================================================
// ESTADO GLOBAL / MUNDO
// ===========================================================================
static uintptr_t g_world = 0;
static uintptr_t g_localPC = 0;
static uintptr_t g_localPawn = 0;
static int g_localTeam = -1;
static std::string g_status = "init";
static int g_frame = 0;

static bool TArrayCount(uintptr_t tarray, int* count, uintptr_t* data) {
    if (!IsValidPtr(tarray)) return false;
    uintptr_t d = Ptr(tarray);
    int32_t n = I32(tarray + 8);
    if (!IsValidPtr(d) || n < 0 || n > 4096) return false;
    *count = n; *data = d;
    return true;
}

// Encuentra el UWorld valido: GameInstance con LocalPlayers y GameState con PlayerArray
static uintptr_t FindWorld() {
    for (int32_t i = 0; i < g_numElements; i++) {
        uintptr_t obj = GetObjectPtr(i);
        if (!IsValidPtr(obj)) continue;
        if (ObjectClassName(obj) != "World") continue;

        uintptr_t gi = Ptr(obj + g_off.World_OwningGameInstance);
        if (!IsValidPtr(gi)) continue;

        int lpCount = 0; uintptr_t lpData = 0;
        if (!TArrayCount(gi + g_off.GI_LocalPlayers, &lpCount, &lpData) || lpCount < 1) continue;

        uintptr_t gs = Ptr(obj + g_off.World_GameState);
        if (!IsValidPtr(gs)) continue;

        uintptr_t w = obj;
        // validar PersistentLevel
        uintptr_t pl = Ptr(w + g_off.World_PersistentLevel);
        if (!IsValidPtr(pl)) continue;

        return w;
    }
    return 0;
}

static void UpdateLocalContext() {
    g_localPC = 0; g_localPawn = 0; g_localTeam = -1;
    if (!IsValidPtr(g_world)) return;

    uintptr_t gi = Ptr(g_world + g_off.World_OwningGameInstance);
    if (!IsValidPtr(gi)) return;
    int lpCount = 0; uintptr_t lpData = 0;
    if (!TArrayCount(gi + g_off.GI_LocalPlayers, &lpCount, &lpData) || lpCount < 1) return;

    uintptr_t lp = Ptr(lpData); // ULocalPlayer*
    if (!IsValidPtr(lp)) return;

    uintptr_t pc = Ptr(lp + g_off.LP_PlayerController);
    if (!IsValidPtr(pc)) {
        // fallback: buscar PC local por flag
        pc = 0;
    }
    if (IsValidPtr(pc)) {
        g_localPC = pc;
        // bIsLocalPlayerController check suave
        g_localPawn = Ptr(pc + g_off.PC_AcknowledgedPawn);
        uintptr_t ps = Ptr(pc + g_off.PC_PlayerState);
        if (IsValidPtr(ps)) g_localTeam = I32(ps + g_off.APS_TeamID);
        // si team no valido, usar Pawn->PlayerState
        if (g_localTeam < 0 && IsValidPtr(g_localPawn)) {
            uintptr_t ps2 = Ptr(g_localPawn + g_off.Pawn_PlayerState);
            if (IsValidPtr(ps2)) g_localTeam = I32(ps2 + g_off.APS_TeamID);
        }
    }
}

// ---------------------------------------------------------------------------
// API publica
// ---------------------------------------------------------------------------
} // namespace (anon)

bool Initialize() {
    if (g_slide == 0) {
        g_slide = _dyld_get_image_vmaddr_slide(0);
        g_base  = 0x100000000 + g_slide;
    }
    if (!DetectNamePoolBlocks()) { g_status = "FNamePool no encontrado"; return false; }
    if (!DetectObjectArray())    { g_status = "GUObjectArray no encontrado"; return false; }
    ResolveGameOffsets();
    g_status = "buscando mundo...";
    return true;
}

bool IsReady() { return IsValidPtr(g_world) && IsValidPtr(g_localPC); }
const char* Status() { return g_status.c_str(); }

// Llamar cada frame; hace lazy-init del mundo
static void Tick() {
    if (!g_objObjects) { Initialize(); return; }
    if (!IsValidPtr(g_world)) {
        g_world = FindWorld();
        if (g_world) { g_status = "mundo OK"; UpdateLocalContext(); }
        return;
    }
    UpdateLocalContext();
}

CameraData GetCamera() {
    Tick();
    CameraData cam{}; cam.valid = false;
    if (!IsValidPtr(g_localPC)) return cam;

    uintptr_t pcm = Ptr(g_localPC + g_off.PC_PlayerCameraManager);
    if (!IsValidPtr(pcm)) return cam;

    uintptr_t pov = pcm + OFF_PCM_CameraCachePrivate + OFF_CameraCache_POV;
    cam.location = Read<FVector>(pov);
    cam.rotation = Read<FRotator>(pov + 0x0C);
    cam.fov      = F32(pov + 0x18);
    cam.valid    = true;
    return cam;
}

std::vector<PlayerInfo> GetPlayers() {
    std::vector<PlayerInfo> out;
    Tick();
    if (!IsValidPtr(g_world)) return out;

    uintptr_t gs = Ptr(g_world + g_off.World_GameState);
    if (!IsValidPtr(gs)) return out;

    int count = 0; uintptr_t data = 0;
    if (!TArrayCount(gs + g_off.GS_PlayerArray, &count, &data)) return out;

    CameraData cam = GetCamera();

    for (int i = 0; i < count; i++) {
        uintptr_t ps = Ptr(data + i * sizeof(uintptr_t));
        if (!IsValidPtr(ps)) continue;

        PlayerInfo pi{};
        pi.teamId = I32(ps + g_off.APS_TeamID);
        pi.isTeammate = (g_localTeam >= 0 && pi.teamId == g_localTeam);

        // nombre
        uintptr_t nameStr = Ptr(ps + g_off.PS_PlayerNamePrivate); // FString.Data
        if (IsValidPtr(nameStr)) {
            // FString: TArray<TCHAR> -> Data ptr, Num @ +8
            int32_t num = I32(ps + g_off.PS_PlayerNamePrivate + 8);
            if (num > 0 && num < 64 && IsValidPtr(nameStr)) {
                // TCHAR en iOS UE4 = UTF-16
                const uint16_t* w = reinterpret_cast<const uint16_t*>(nameStr);
                int n = num < 48 ? num : 48;
                for (int k = 0; k < n; k++) pi.name += (w[k] < 128) ? (char)w[k] : '?';
            }
        }

        uintptr_t pawn = Ptr(ps + g_off.PS_PawnPrivate);
        if (!IsValidPtr(pawn) || pawn == g_localPawn) continue;
        pi.pawn = pawn;

        uintptr_t root = Ptr(pawn + g_off.Actor_RootComponent);
        if (!IsValidPtr(root)) continue;
        pi.rootComponent = root;

        // posicion: RelativeLocation del root (root sin parent = world pos)
        FVector loc = Read<FVector>(root + g_off.SC_RelativeLocation);
        // sanity
        if (!std::isfinite(loc.X) || fabsf(loc.X) > 1e7f) continue;
        pi.feet = loc;

        // altura por capsula
        float h = 180.f;
        uintptr_t cap = Ptr(pawn + g_off.Char_CapsuleComponent);
        if (IsValidPtr(cap)) {
            float hh = F32(cap + g_off.Cap_HalfHeight);
            float rr = F32(cap + g_off.Cap_Radius);
            if (hh > 10 && hh < 500 && rr > 5 && rr < 200)
                h = (hh + rr) * 2.f;
        }
        pi.height = h;

        if (cam.valid) {
            FVector delta{ loc.X - cam.location.X, loc.Y - cam.location.Y, loc.Z - cam.location.Z };
            pi.distance = sqrtf(delta.X*delta.X + delta.Y*delta.Y + delta.Z*delta.Z) / 100.f;
        }
        out.push_back(pi);
    }
    return out;
}

// ---------------------------------------------------------------------------
// WorldToScreen — proyeccion UE4 (FOV horizontal)
// ---------------------------------------------------------------------------
bool WorldToScreen(const FVector& world, FVector2D& out, const CameraData& cam, int W, int H) {
    if (!cam.valid || cam.fov <= 1.f) return false;

    float pitch = cam.rotation.Pitch * (float)3.14159265358979323846 / 180.f;
    float yaw   = cam.rotation.Yaw   * (float)3.14159265358979323846 / 180.f;
    float roll  = cam.rotation.Roll  * (float)3.14159265358979323846 / 180.f;

    float SP = sinf(pitch), CP = cosf(pitch);
    float SY = sinf(yaw),   CY = cosf(yaw);
    float SR = sinf(roll),  CR = cosf(roll);

    // ejes de camara UE4 (X=forward, Y=right, Z=up)
    FVector axisX{ CP*CY, CP*SY, SP };
    FVector axisY{ SR*SP*CY - CR*SY, SR*SP*SY + CR*CY, -SR*CP };
    FVector axisZ{ -(CR*SP*CY + SR*SY), CY*SR - CR*SP*SY, CR*CP };

    FVector d{ world.X - cam.location.X, world.Y - cam.location.Y, world.Z - cam.location.Z };
    float cx = d.X*axisY.X + d.Y*axisY.Y + d.Z*axisY.Z; // right
    float cy = d.X*axisZ.X + d.Y*axisZ.Y + d.Z*axisZ.Z; // up
    float cz = d.X*axisX.X + d.Y*axisX.Y + d.Z*axisX.Z; // forward(depth)

    if (cz < 1.f) return false;

    float aspect = (float)W / (float)H;
    float tanHalfFov = tanf(cam.fov * (float)3.14159265358979323846 / 360.f); // FOV/2 horizontal

    // formula estandar UE4: X usa centroX, Y usa centroX/aspect... probamos version comun
    float sx = (float)W * 0.5f + (cx / tanHalfFov) * ((float)W * 0.5f) / cz;
    float sy = (float)H * 0.5f - (cy / tanHalfFov) * ((float)W * 0.5f) / (cz * aspect);

    if (!std::isfinite(sx) || !std::isfinite(sy)) return false;
    out.X = sx; out.Y = sy;
    return true;
}

} // namespace UE4
