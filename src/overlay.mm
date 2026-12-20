#import "overlay.h"
#include "ue4.h"
#include "imgui.h"
#include "imgui_impl_metal.h"
#include <Metal/Metal.h>
#import <MetalKit/MetalKit.h>
#include <QuartzCore/QuartzCore.h>
#include <cmath>

// ============================================================================
// CONFIG
// ============================================================================
struct CheatConfig {
    bool menuVisible = true;
    bool espBox      = false;
    bool espTeam     = false;   // mostrar teammates
    bool espName     = true;
    bool espDistance = true;
    float espMaxDist = 500.f;   // metros
    ImVec4 espColorEnemy    = ImVec4(1.00f, 0.20f, 0.20f, 1.00f);
    ImVec4 espColorTeam     = ImVec4(0.20f, 0.80f, 1.00f, 1.00f);
    ImVec4 espColorHidden   = ImVec4(0.60f, 0.60f, 0.60f, 1.00f);
} g_cfg;

static UIWindow* g_overlayWindow = nil;

// ============================================================================
// Metal view con ImGui
// ============================================================================
@interface CheatMTKView : MTKView
@end

@implementation CheatMTKView
- (void)touchesBegan:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    UITouch* t = touches.anyObject;
    CGPoint p = [t locationInView:self];
    ImGuiIO& io = ImGui::GetIO();
    io.AddMousePosEvent(p.x, p.y);
    io.AddMouseButtonEvent(0, true);
}
- (void)touchesMoved:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    UITouch* t = touches.anyObject;
    CGPoint p = [t locationInView:self];
    ImGui::GetIO().AddMousePosEvent(p.x, p.y);
}
- (void)touchesEnded:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    ImGui::GetIO().AddMouseButtonEvent(0, false);
}
- (void)touchesCancelled:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    ImGui::GetIO().AddMouseButtonEvent(0, false);
}
@end

@interface CheatRenderer : NSObject <MTKViewDelegate>
@property (nonatomic, strong) id<MTLDevice> device;
@property (nonatomic, strong) id<MTLCommandQueue> cmdQueue;
@end

@implementation CheatRenderer
- (void)drawInMTKView:(MTKView*)view {
    ImGuiIO& io = ImGui::GetIO();
    io.DisplaySize = ImVec2(view.bounds.size.width, view.bounds.size.height);
    CGFloat scale = view.window.screen.scale ?: UIScreen.mainScreen.scale;
    io.DisplayFramebufferScale = ImVec2(scale, scale);
    io.DeltaTime = 1.0f / 60.0f;

    MTLRenderPassDescriptor* rpd = view.currentRenderPassDescriptor;
    if (!rpd) return;
    id<CAMetalDrawable> drawable = view.currentDrawable;
    if (!drawable) return;

    ImGui_ImplMetal_NewFrame(rpd);
    ImGui::NewFrame();

    RenderMenuAndESP();

    ImGui::Render();

    id<MTLCommandBuffer> cmd = [_cmdQueue commandBuffer];
    id<MTLRenderCommandEncoder> enc = [cmd renderCommandEncoderWithDescriptor:rpd];
    ImGui_ImplMetal_RenderDrawData(ImGui::GetDrawData(), cmd, enc);
    [enc endEncoding];
    [cmd presentDrawable:drawable];
    [cmd commit];
}
- (void)mtkView:(MTKView*)view drawableSizeWillChange:(CGSize)size {}
@end

// ============================================================================
// Menu + ESP
// ============================================================================
static void RenderMenuAndESP();

static void DrawESPBox(ImDrawList* dl, const ImVec2& top, const ImVec2& bot, ImU32 col) {
    float h = bot.y - top.y;
    if (h < 4.f) return;
    float w = h * 0.45f;
    float cx = (top.x + bot.x) * 0.5f;
    dl->AddRect(ImVec2(cx - w*0.5f, top.y), ImVec2(cx + w*0.5f, bot.y), col, 0.f, 0, 1.5f);
}

static void RenderMenuAndESP() {
    ImGuiStyle& style = ImGui::GetStyle();
    style.WindowRounding = 8.f;

    // --- ESP (siempre en background draw list) ---
    ImDrawList* bg = ImGui::GetBackgroundDrawList();
    if (g_cfg.espBox) {
        UE4::CameraData cam = UE4::GetCamera();
        if (cam.valid) {
            ImVec2 display = ImGui::GetIO().DisplaySize;
            auto players = UE4::GetPlayers();
            for (auto& p : players) {
                if (p.isTeammate && !g_cfg.espTeam) continue;
                if (p.distance > g_cfg.espMaxDist) continue;

                UE4::FVector head{ p.feet.X, p.feet.Y, p.feet.Z + p.height };
                UE4::FVector2D sFeet, sHead;
                if (!UE4::WorldToScreen(p.feet, sFeet, cam, (int)display.x, (int)display.y)) continue;
                if (!UE4::WorldToScreen(head, sHead, cam, (int)display.x, (int)display.y)) continue;

                ImU32 col = ImGui::GetColorU32(p.isTeammate ? g_cfg.espColorTeam : g_cfg.espColorEnemy);
                DrawESPBox(bg, ImVec2(sHead.X, sHead.Y), ImVec2(sFeet.X, sFeet.Y), col);

                if (g_cfg.espDistance) {
                    char buf[64];
                    snprintf(buf, sizeof(buf), "%.0fm", p.distance);
                    ImVec2 ts = ImGui::CalcTextSize(buf);
                    bg->AddText(ImVec2(sFeet.X - ts.x*0.5f, sFeet.Y + 2.f), col, buf);
                }
                if (g_cfg.espName && !p.name.empty()) {
                    ImVec2 ts = ImGui::CalcTextSize(p.name.c_str());
                    bg->AddText(ImVec2(sFeet.X - ts.x*0.5f, sFeet.Y + 14.f), col, p.name.c_str());
                }
            }
        }
    }

    // --- Menu ---
    // sincronizar passthrough de toques con visibilidad del menu
    if (g_overlayWindow) g_overlayWindow.userInteractionEnabled = g_cfg.menuVisible;

    if (g_cfg.menuVisible) {
        ImGui::SetNextWindowSize(ImVec2(340, 300), ImGuiCond_FirstUseEver);
        if (ImGui::Begin("Apex IPA", &g_cfg.menuVisible, ImGuiWindowFlags_NoCollapse)) {
            if (ImGui::BeginTabBar("tabs")) {
                if (ImGui::BeginTabItem("Visuals")) {
                    ImGui::Checkbox("ESP Box", &g_cfg.espBox);
                    ImGui::Checkbox("Ver Equipo", &g_cfg.espTeam);
                    ImGui::Checkbox("Nombre", &g_cfg.espName);
                    ImGui::Checkbox("Distancia", &g_cfg.espDistance);
                    ImGui::SliderFloat("Distancia max", &g_cfg.espMaxDist, 50.f, 1000.f, "%.0f m");
                    ImGui::Separator();
                    ImGui::ColorEdit4("Enemigo", (float*)&g_cfg.espColorEnemy);
                    ImGui::ColorEdit4("Equipo", (float*)&g_cfg.espColorTeam);
                    ImGui::EndTabItem();
                }
                ImGui::EndTabBar();
            }
            ImGui::Separator();
            ImGui::TextDisabled("%s", UE4::Status());
        }
        ImGui::End();
    }
}

// ============================================================================
// Overlay manager
// ============================================================================
@interface FloatingButton : UIButton
@end
@implementation FloatingButton
@end

@implementation ApexOverlay {
    UIWindow* _window;
    UIWindow* _btnWindow;
    CheatRenderer* _renderer;
}

+ (instancetype)shared {
    static ApexOverlay* s = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [[ApexOverlay alloc] init]; });
    return s;
}

- (void)show {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self->_window) return;

        // encontrar window scene
        UIWindow* base = nil;
        for (UIScene* scene in UIApplication.sharedApplication.connectedScenes) {
            if ([scene isKindOfClass:[UIWindowScene class]]) {
                for (UIWindow* w in ((UIWindowScene*)scene).windows) {
                    if (w.isKeyWindow) { base = w; break; }
                }
                if (!base) base = ((UIWindowScene*)scene).windows.firstObject;
            }
        }
        if (!base) {
            // fallback: primer window tras un delay
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2*NSEC_PER_SEC), dispatch_get_main_queue(), ^{ [self show]; });
            return;
        }

        UIWindowScene* scene = base.windowScene;
        CGRect screen = scene ? scene.coordinateSpace.bounds : UIScreen.mainScreen.bounds;
        _window = [[UIWindow alloc] initWithWindowScene:scene];
        _window.frame = screen;
        _window.windowLevel = UIWindowLevelAlert + 100;
        _window.backgroundColor = UIColor.clearColor;
        _window.opaque = NO;
        _window.rootViewController = [[UIViewController alloc] init];
        _window.rootViewController.view.backgroundColor = UIColor.clearColor;

        // ImGui
        IMGUI_CHECKVERSION();
        ImGui::CreateContext();
        ImGuiIO& io = ImGui::GetIO();
        io.IniFilename = nullptr;
        ImGui::StyleColorsDark();

        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        CheatMTKView* mtk = [[CheatMTKView alloc] initWithFrame:screen device:device];
        mtk.colorPixelFormat = MTLPixelFormatBGRA8Unorm;
        mtk.depthStencilPixelFormat = MTLPixelFormatInvalid;
        mtk.framebufferOnly = NO;
        mtk.opaque = NO;
        mtk.enableSetNeedsDisplay = NO;
        mtk.paused = NO;
        mtk.preferredFramesPerSecond = 60;
        mtk.backgroundColor = UIColor.clearColor;
        mtk.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [_window.rootViewController.view addSubview:mtk];

        _renderer = [[CheatRenderer alloc] init];
        _renderer.device = device;
        _renderer.cmdQueue = [device newCommandQueue];
        mtk.delegate = _renderer;

        ImGui_ImplMetal_Init(device);
        ImGui_ImplMetal_CreateFontsTexture(device);

        [_window makeKeyAndVisible];

        // ventana pequeña con botón para reabrir el menú (siempre interactiva)
        _btnWindow = [[UIWindow alloc] initWithWindowScene:scene];
        _btnWindow.frame = CGRectMake(16, 120, 64, 64);
        _btnWindow.windowLevel = UIWindowLevelAlert + 101;
        _btnWindow.backgroundColor = UIColor.clearColor;
        _btnWindow.opaque = NO;
        _btnWindow.rootViewController = [[UIViewController alloc] init];
        _btnWindow.rootViewController.view.backgroundColor = UIColor.clearColor;
        _btnWindow.rootViewController.view.userInteractionEnabled = YES;

        UIButton* btn = [UIButton buttonWithType:UIButtonTypeCustom];
        btn.frame = CGRectMake(0, 0, 64, 64);
        btn.backgroundColor = [UIColor colorWithWhite:0 alpha:0.5];
        btn.layer.cornerRadius = 12;
        [btn setTitle:@"≡" forState:UIControlStateNormal];
        [btn setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
        btn.titleLabel.font = [UIFont boldSystemFontOfSize:28];
        [btn addTarget:self action:@selector(toggleMenu) forControlEvents:UIControlEventTouchUpInside];
        [_btnWindow.rootViewController.view addSubview:btn];
        _btnWindow.hidden = g_cfg.menuVisible;
        [_btnWindow makeKeyAndVisible];

        _window.userInteractionEnabled = g_cfg.menuVisible;
        g_overlayWindow = _window;
        NSLog(@"[ApexCheat] overlay creado");
    });
}

- (void)toggleMenu {
    g_cfg.menuVisible = !g_cfg.menuVisible;
    _btnWindow.hidden = g_cfg.menuVisible;
}

@end
