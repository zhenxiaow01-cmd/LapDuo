import LapDuoCore
import SwiftUI

@main
struct LapDuoApp: App {
    @StateObject private var settings = LapDuoSettingsStore()
    @StateObject private var session = RemoteSessionClient()

    var body: some Scene {
        WindowGroup {
            LapDuoRootView(session: session, settings: settings)
                .onAppear {
                    session.onTrustedHostBound = { boundPayload in
                        settings.upsertHost(boundPayload)
                    }
                }
                .onOpenURL { url in
                    if let payload = HostPairingPayload.parse(qrString: url.absoluteString) {
                        TapticEngineManager.shared.aiMacroFire()
                        settings.upsertHost(payload)
                        session.connect(
                            payload: payload,
                            preferTailscale: false,
                            fps: settings.streamFPS,
                            quality: settings.streamQuality,
                            preset: settings.qualityPreset
                        )
                    }
                }
        }
    }
}
