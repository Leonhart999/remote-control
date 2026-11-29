import SwiftUI

/// Full-screen remote desktop with the floating toolbar, key bar and the two wheels.
struct SessionView: View {
    @ObservedObject var model: AppModel
    @StateObject private var screen = ScreenController()
    @StateObject private var modifiers = KeyModifiers()
    @State private var keyBarOpen = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            GeometryReader { geo in
                RemoteScreen(
                    model: model,
                    controller: screen,
                    onToggleKeyboard: { toggleKeyBar() },
                    onReleaseModifiers: { modifiers.releaseArmed() },
                    latchedModifier: { scan in modifiers.state(scan) != .off }
                )
                .onAppear { model.updateViewport(geo.size, scale: displayScale) }
                .onChange(of: geo.size) { size in model.updateViewport(size, scale: displayScale) }
            }
            .ignoresSafeArea()

            // The animation is scoped to the overlay, so the wheels and toolbar are not faded.
            ZStack {
                if !isStreaming {
                    ConnectingOverlay(model: model)
                }
            }
            .animation(Theme.Motion.fade, value: isStreaming)

            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                // Toolbar and key bar share one glass container so they sample the same region;
                // the container spacing is below the stack spacing, so they stay separate at rest.
                GlassGroup(spacing: Theme.Spacing.s) {
                    VStack(spacing: Theme.Spacing.m) {
                        SessionToolbar(model: model, screen: screen, keyBarOpen: keyBarOpen) {
                            toggleKeyBar()
                        }
                        if keyBarOpen {
                            KeyBar(model: model, modifiers: modifiers) { closeKeyBar() }
                                .glassMaterializeTransition(fallback: keyBarFallbackTransition)
                        }
                    }
                }
                .frame(maxWidth: .infinity)

                // Stats chip stacks under whatever is open, so it never covers the key bar.
                if model.showStatsHud && model.phase == .connected {
                    StatsHud(stats: model.stats)
                        .allowsHitTesting(false)
                }
            }
            .padding(.top, Theme.Spacing.s)
            .padding(.horizontal, Theme.Spacing.m)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

            if isStreaming {
                wheels
            }

            SessionToast(message: model.toast, clearsWheel: isStreaming)
        }
        .environment(\.colorScheme, .dark)
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .defersSystemGestures(on: .all)
        .onAppear {
            modifiers.model = model
            model.onReleasedAll = { [weak m = modifiers] in m?.forget() }
            model.onPictureChange = { [weak s = screen] in s?.cancelInput() }
            modifiers.beforeChange = { [weak s = screen] in s?.flushPendingTap() }
        }
        .onDisappear {
            modifiers.releaseAll()
            model.onReleasedAll = {}
            model.onPictureChange = {}
        }
    }

    /// Bottom left: pan wheel while zoomed. Bottom right: scroll wheel. Both stay up while typing.
    private var wheels: some View {
        HStack(alignment: .bottom) {
            if screen.zoomed {
                PanWheel(
                    onPan: { nx, ny, dt in screen.panStep(nx: nx, ny: ny, dt: dt) },
                    onEnd: { screen.panEnded() }
                )
                .frame(width: Theme.Size.wheel, height: Theme.Size.wheel)
                .transition(.scale(scale: 0.84).combined(with: .opacity))
            }
            Spacer(minLength: 0)
            ScrollWheel(
                onStart: { screen.prepareWheel() },
                onStep: { delta, horizontal in model.bridge.wheel(delta, horizontal: horizontal) }
            )
            .frame(width: Theme.Size.wheel, height: Theme.Size.wheel)
        }
        .padding(.horizontal, Theme.Spacing.xl)
        .padding(.bottom, Theme.Spacing.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .animation(reduceMotion ? Theme.Motion.fade : Theme.Motion.quick, value: screen.zoomed)
    }

    /// True once the session is connected and the first video frame has arrived.
    private var isStreaming: Bool {
        model.phase == .connected && model.hasFirstFrame
    }

    /// Before iOS 26 the key bar slides down from the toolbar; under Reduce Motion it only fades.
    /// On iOS 26 the system materialize transition is used and adapts by itself.
    private var keyBarFallbackTransition: AnyTransition {
        reduceMotion ? AnyTransition.opacity : AnyTransition.move(edge: .top).combined(with: .opacity)
    }

    private var keyBarAnimation: Animation {
        reduceMotion ? Theme.Motion.fade : Theme.Motion.quick
    }

    private func toggleKeyBar() {
        if keyBarOpen {
            closeKeyBar()
        } else {
            withAnimation(keyBarAnimation) {
                keyBarOpen = true
            }
        }
    }

    private func closeKeyBar() {
        withAnimation(keyBarAnimation) {
            keyBarOpen = false
        }
        modifiers.releaseAll()
        screen.focusScreen()
    }
}
