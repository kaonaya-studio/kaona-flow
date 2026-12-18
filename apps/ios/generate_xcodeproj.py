#!/usr/bin/env python3
"""
Generates a complete, clean Xcode 15/16/27 project (`KaonaSpeech.xcodeproj/project.pbxproj`)
for Kaona Speech iOS v3.7.0 (Build 28) containing:
  1. `KaonaSpeechApp` (iOS Main App with FlowAudioDaemon + Translate/Camera Lens + Conference Mode + Dis Kaona Agent + Local A18 Pro Models + Continuity Mic + Dynamic Island)
  2. `KaonaSpeechKeyboard` (French AZERTY Keyboard + Smart Reply + QuickPath Glide)
  3. `KaonaSpeechWidgets` (Dynamic Island Live Activity + Lock/Home Widgets + iOS 18 Control Center Controls)
  4. `KaonaSpeechShareExtension` (WhatsApp / Telegram / Instagram / Mail / Files Voice Message Transcriber & Summarizer)
  5. `KaonaSpeechWatch` (Standalone watchOS 10+ Companion App)
"""
import os
import json
import shutil
from pathlib import Path

ROOT = Path(__file__).resolve().parent
XCODEPROJ = ROOT / "KaonaSpeech.xcodeproj"
XCODEPROJ.mkdir(parents=True, exist_ok=True)

# 1. Create Assets.xcassets with AppIcon & OrbSoft imageset
ASSETS = ROOT / "Assets.xcassets"
APPICON = ASSETS / "AppIcon.appiconset"
ORBSOFT = ASSETS / "OrbSoft.imageset"
APPICON.mkdir(parents=True, exist_ok=True)
ORBSOFT.mkdir(parents=True, exist_ok=True)

ASSETS.joinpath("Contents.json").write_text(
    json.dumps({"info": {"author": "xcode", "version": 1}}, indent=2), encoding="utf-8"
)

if (ROOT / "orb-soft.png").exists():
    shutil.copyfile(ROOT / "orb-soft.png", ORBSOFT / "orb-soft.png")

if (ROOT / "app-icon-light.png").exists():
    shutil.copyfile(ROOT / "app-icon-light.png", APPICON / "AppIcon-1024.png")
elif (ROOT / "orb-soft.png").exists():
    shutil.copyfile(ROOT / "orb-soft.png", APPICON / "AppIcon-1024.png")
    os.system(f'sips -z 1024 1024 "{APPICON / "AppIcon-1024.png"}" >/dev/null 2>&1 || true')

APPICON.joinpath("Contents.json").write_text(
    json.dumps(
        {
            "images": [
                {
                    "filename": "AppIcon-1024.png",
                    "idiom": "universal",
                    "platform": "ios",
                    "size": "1024x1024",
                }
            ],
            "info": {"author": "xcode", "version": 1},
        },
        indent=2,
    ),
    encoding="utf-8",
)

ORBSOFT.joinpath("Contents.json").write_text(
    json.dumps(
        {
            "images": [
                {"filename": "orb-soft.png", "idiom": "universal", "scale": "1x"},
                {"idiom": "universal", "scale": "2x"},
                {"idiom": "universal", "scale": "3x"},
            ],
            "info": {"author": "xcode", "version": 1},
        },
        indent=2,
    ),
    encoding="utf-8",
)

pbxproj = """// !$*UTF8*$!
{
	archiveVersion = 1;
	classes = {
	};
	objectVersion = 56;
	objects = {

/* Begin PBXBuildFile section */
		A1000001 /* KaonaSharedConfig.swift in Sources (App) */ = {isa = PBXBuildFile; fileRef = F1000001 /* KaonaSharedConfig.swift */; };
		A1000002 /* FlowAudioDaemon.swift in Sources (App) */ = {isa = PBXBuildFile; fileRef = F1000002 /* FlowAudioDaemon.swift */; };
		A1000003 /* KaonaSpeechApp.swift in Sources (App) */ = {isa = PBXBuildFile; fileRef = F1000003 /* KaonaSpeechApp.swift */; };
		A1000004 /* Assets.xcassets in Resources (App) */ = {isa = PBXBuildFile; fileRef = F1000005 /* Assets.xcassets */; };
		A1000005 /* KaonaSharedConfig.swift in Sources (Keyboard) */ = {isa = PBXBuildFile; fileRef = F1000001 /* KaonaSharedConfig.swift */; };
		A1000006 /* KeyboardViewController.swift in Sources (Keyboard) */ = {isa = PBXBuildFile; fileRef = F1000004 /* KeyboardViewController.swift */; };
		A1000007 /* Assets.xcassets in Resources (Keyboard) */ = {isa = PBXBuildFile; fileRef = F1000005 /* Assets.xcassets */; };
		A1000008 /* KaonaSpeechKeyboard.appex in Embed App Extensions */ = {isa = PBXBuildFile; fileRef = P1000002 /* KaonaSpeechKeyboard.appex */; settings = {ATTRIBUTES = (RemoveHeadersOnCopy, ); }; };
		A1000009 /* KaonaLocalization.swift in Sources (App) */ = {isa = PBXBuildFile; fileRef = F1000009 /* KaonaLocalization.swift */; };
		A1000010 /* KaonaLocalization.swift in Sources (Keyboard) */ = {isa = PBXBuildFile; fileRef = F1000009 /* KaonaLocalization.swift */; };
		A1000011 /* KaonaIdClient.swift in Sources (App) */ = {isa = PBXBuildFile; fileRef = F1000010 /* KaonaIdClient.swift */; };
		A1000012 /* KaonaFrenchTypingEngine.swift in Sources (Keyboard) */ = {isa = PBXBuildFile; fileRef = F1000011 /* KaonaFrenchTypingEngine.swift */; };
		A1000013 /* KaonaLiveActivityAttributes.swift in Sources (App) */ = {isa = PBXBuildFile; fileRef = F1000012 /* KaonaLiveActivityAttributes.swift */; };
		A1000014 /* KaonaLocalModelManager.swift in Sources (App) */ = {isa = PBXBuildFile; fileRef = F1000013 /* KaonaLocalModelManager.swift */; };
		A1000015 /* KaonaSmartReplyEngine.swift in Sources (Keyboard) */ = {isa = PBXBuildFile; fileRef = F1000014 /* KaonaSmartReplyEngine.swift */; };
		A1000016 /* KaonaSharedConfig.swift in Sources (Widgets) */ = {isa = PBXBuildFile; fileRef = F1000001 /* KaonaSharedConfig.swift */; };
		A1000017 /* KaonaLocalization.swift in Sources (Widgets) */ = {isa = PBXBuildFile; fileRef = F1000009 /* KaonaLocalization.swift */; };
		A1000018 /* KaonaLiveActivityAttributes.swift in Sources (Widgets) */ = {isa = PBXBuildFile; fileRef = F1000012 /* KaonaLiveActivityAttributes.swift */; };
		A1000019 /* KaonaWidgetsBundle.swift in Sources (Widgets) */ = {isa = PBXBuildFile; fileRef = F1000015 /* KaonaWidgetsBundle.swift */; };
		A1000020 /* Assets.xcassets in Resources (Widgets) */ = {isa = PBXBuildFile; fileRef = F1000005 /* Assets.xcassets */; };
		A1000021 /* KaonaSpeechWidgets.appex in Embed App Extensions */ = {isa = PBXBuildFile; fileRef = P1000003 /* KaonaSpeechWidgets.appex */; settings = {ATTRIBUTES = (RemoveHeadersOnCopy, ); }; };
		A1000022 /* KaonaSharedConfig.swift in Sources (Share) */ = {isa = PBXBuildFile; fileRef = F1000001 /* KaonaSharedConfig.swift */; };
		A1000023 /* KaonaLocalization.swift in Sources (Share) */ = {isa = PBXBuildFile; fileRef = F1000009 /* KaonaLocalization.swift */; };
		A1000024 /* ShareViewController.swift in Sources (Share) */ = {isa = PBXBuildFile; fileRef = F1000017 /* ShareViewController.swift */; };
		A1000025 /* Assets.xcassets in Resources (Share) */ = {isa = PBXBuildFile; fileRef = F1000005 /* Assets.xcassets */; };
		A1000026 /* KaonaSpeechShareExtension.appex in Embed App Extensions */ = {isa = PBXBuildFile; fileRef = P1000004 /* KaonaSpeechShareExtension.appex */; settings = {ATTRIBUTES = (RemoveHeadersOnCopy, ); }; };
		A1000027 /* KaonaSpeechWatchApp.swift in Sources (Watch) */ = {isa = PBXBuildFile; fileRef = F1000019 /* KaonaSpeechWatchApp.swift */; };
		A1000028 /* KaonaAssistantAgent.swift in Sources (App) */ = {isa = PBXBuildFile; fileRef = F1000021 /* KaonaAssistantAgent.swift */; };
		A1000029 /* KaonaTranslateStudio.swift in Sources (App) */ = {isa = PBXBuildFile; fileRef = F1000022 /* KaonaTranslateStudio.swift */; };
		A100004A /* KaonaOfflineTranslation.swift in Sources (App) */ = {isa = PBXBuildFile; fileRef = F1000036 /* KaonaOfflineTranslation.swift */; };
		A1000030 /* KaonaConferenceStudio.swift in Sources (App) */ = {isa = PBXBuildFile; fileRef = F1000023 /* KaonaConferenceStudio.swift */; };
		A1000031 /* KaonaLiveActivityAttributes.swift in Sources (Keyboard) */ = {isa = PBXBuildFile; fileRef = F1000012 /* KaonaLiveActivityAttributes.swift */; };
		A1000032 /* KaonaPogoSearchCatalog.swift in Sources (App) */ = {isa = PBXBuildFile; fileRef = F1000024 /* KaonaPogoSearchCatalog.swift */; };
		A1000033 /* KaonaPogoSearchCatalog.swift in Sources (Keyboard) */ = {isa = PBXBuildFile; fileRef = F1000024 /* KaonaPogoSearchCatalog.swift */; };
		A1000034 /* KaonaPogoVectorIcons.swift in Sources (App) */ = {isa = PBXBuildFile; fileRef = F1000025 /* KaonaPogoVectorIcons.swift */; };
		A1000035 /* KaonaPogoVectorIcons.swift in Sources (Keyboard) */ = {isa = PBXBuildFile; fileRef = F1000025 /* KaonaPogoVectorIcons.swift */; };
		A1000036 /* KaonaMemoryEngine.swift in Sources (App) */ = {isa = PBXBuildFile; fileRef = F1000026 /* KaonaMemoryEngine.swift */; };
		A1000037 /* KaonaMemoryEngine.swift in Sources (Keyboard) */ = {isa = PBXBuildFile; fileRef = F1000026 /* KaonaMemoryEngine.swift */; };
		A1000038 /* KaonaEmojiCatalog.swift in Sources (App) */ = {isa = PBXBuildFile; fileRef = F1000027 /* KaonaEmojiCatalog.swift */; };
		A1000039 /* KaonaEmojiCatalog.swift in Sources (Keyboard) */ = {isa = PBXBuildFile; fileRef = F1000027 /* KaonaEmojiCatalog.swift */; };
		A1000040 /* KaonaCalendarRemindersBridge.swift in Sources (App) */ = {isa = PBXBuildFile; fileRef = F1000028 /* KaonaCalendarRemindersBridge.swift */; };
		A1000041 /* KaonaPromptArchitectStudio.swift in Sources (App) */ = {isa = PBXBuildFile; fileRef = F1000029 /* KaonaPromptArchitectStudio.swift */; };
		A1000042 /* KaonaIdClient.swift in Sources (Keyboard) */ = {isa = PBXBuildFile; fileRef = F1000010 /* KaonaIdClient.swift */; };
		A1000043 /* KaonaClipboardVaultStore.swift in Sources (App) */ = {isa = PBXBuildFile; fileRef = F1000030 /* KaonaClipboardVaultStore.swift */; };
		A1000044 /* KaonaClipboardVaultStore.swift in Sources (Keyboard) */ = {isa = PBXBuildFile; fileRef = F1000030 /* KaonaClipboardVaultStore.swift */; };
		A1000045 /* KaonaDirectKeyboardDictationEngine.swift in Sources (Keyboard) */ = {isa = PBXBuildFile; fileRef = F1000031 /* KaonaDirectKeyboardDictationEngine.swift */; };
		A1000054 /* KaonaGeminiRequest.swift in Sources (App) */ = {isa = PBXBuildFile; fileRef = F1000037 /* KaonaGeminiRequest.swift */; };
		A1000055 /* KaonaGeminiRequest.swift in Sources (Keyboard) */ = {isa = PBXBuildFile; fileRef = F1000037 /* KaonaGeminiRequest.swift */; };
		A1000056 /* KaonaGeminiRequest.swift in Sources (Share) */ = {isa = PBXBuildFile; fileRef = F1000037 /* KaonaGeminiRequest.swift */; };
		A1000057 /* KaonaGeminiRequest.swift in Sources (Watch) */ = {isa = PBXBuildFile; fileRef = F1000037 /* KaonaGeminiRequest.swift */; };
		A1000050 /* KaonaNetworkGate.swift in Sources (App) */ = {isa = PBXBuildFile; fileRef = F1000038 /* KaonaNetworkGate.swift */; };
		A1000051 /* KaonaNetworkGate.swift in Sources (Keyboard) */ = {isa = PBXBuildFile; fileRef = F1000038 /* KaonaNetworkGate.swift */; };
		A1000052 /* KaonaNetworkGate.swift in Sources (Widgets) */ = {isa = PBXBuildFile; fileRef = F1000038 /* KaonaNetworkGate.swift */; };
		A1000053 /* KaonaNetworkGate.swift in Sources (Share) */ = {isa = PBXBuildFile; fileRef = F1000038 /* KaonaNetworkGate.swift */; };
		A1000046 /* PrivacyInfo.xcprivacy in Resources (App) */ = {isa = PBXBuildFile; fileRef = F1000032 /* PrivacyInfo.xcprivacy */; };
		A1000047 /* PrivacyInfo.xcprivacy in Resources (Keyboard) */ = {isa = PBXBuildFile; fileRef = F1000033 /* PrivacyInfo.xcprivacy */; };
		A1000048 /* PrivacyInfo.xcprivacy in Resources (Widgets) */ = {isa = PBXBuildFile; fileRef = F1000034 /* PrivacyInfo.xcprivacy */; };
		A1000049 /* PrivacyInfo.xcprivacy in Resources (Share) */ = {isa = PBXBuildFile; fileRef = F1000035 /* PrivacyInfo.xcprivacy */; };
/* End PBXBuildFile section */

/* Begin PBXContainerItemProxy section */
		C1000001 /* PBXContainerItemProxy */ = {
			isa = PBXContainerItemProxy;
			containerPortal = R1000001 /* Project object */;
			proxyType = 1;
			remoteGlobalIDString = T1000002;
			remoteInfo = KaonaSpeechKeyboard;
		};
		C1000002 /* PBXContainerItemProxy */ = {
			isa = PBXContainerItemProxy;
			containerPortal = R1000001 /* Project object */;
			proxyType = 1;
			remoteGlobalIDString = T1000003;
			remoteInfo = KaonaSpeechWidgets;
		};
		C1000003 /* PBXContainerItemProxy */ = {
			isa = PBXContainerItemProxy;
			containerPortal = R1000001 /* Project object */;
			proxyType = 1;
			remoteGlobalIDString = T1000004;
			remoteInfo = KaonaSpeechShareExtension;
		};
/* End PBXContainerItemProxy section */

/* Begin PBXCopyFilesBuildPhase section */
		E1000001 /* Embed App Extensions */ = {
			isa = PBXCopyFilesBuildPhase;
			buildActionMask = 2147483647;
			dstPath = "";
			dstSubfolderSpec = 13;
			files = (
				A1000008 /* KaonaSpeechKeyboard.appex in Embed App Extensions */,
				A1000021 /* KaonaSpeechWidgets.appex in Embed App Extensions */,
				A1000026 /* KaonaSpeechShareExtension.appex in Embed App Extensions */,
			);
			name = "Embed App Extensions";
			runOnlyForDeploymentPostprocessing = 0;
		};
/* End PBXCopyFilesBuildPhase section */

/* Begin PBXFileReference section */
		F1000001 /* KaonaSharedConfig.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = Shared/KaonaSharedConfig.swift; sourceTree = "<group>"; };
		F1000002 /* FlowAudioDaemon.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = KaonaSpeechApp/FlowAudioDaemon.swift; sourceTree = "<group>"; };
		F1000003 /* KaonaSpeechApp.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = KaonaSpeechApp/KaonaSpeechApp.swift; sourceTree = "<group>"; };
		F1000004 /* KeyboardViewController.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = KaonaSpeechKeyboard/KeyboardViewController.swift; sourceTree = "<group>"; };
		F1000005 /* Assets.xcassets */ = {isa = PBXFileReference; lastKnownFileType = folder.assetcatalog; path = Assets.xcassets; sourceTree = "<group>"; };
		F1000006 /* Info.plist */ = {isa = PBXFileReference; lastKnownFileType = text.plist.xml; path = KaonaSpeechApp/Info.plist; sourceTree = "<group>"; };
		F1000007 /* Info.plist */ = {isa = PBXFileReference; lastKnownFileType = text.plist.xml; path = KaonaSpeechKeyboard/Info.plist; sourceTree = "<group>"; };
		F1000008 /* KaonaSpeech.entitlements */ = {isa = PBXFileReference; lastKnownFileType = text.plist.entitlements; path = KaonaSpeech.entitlements; sourceTree = "<group>"; };
		F1000009 /* KaonaLocalization.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = Shared/KaonaLocalization.swift; sourceTree = "<group>"; };
		F1000010 /* KaonaIdClient.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = Shared/KaonaIdClient.swift; sourceTree = "<group>"; };
		F1000011 /* KaonaFrenchTypingEngine.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = KaonaSpeechKeyboard/KaonaFrenchTypingEngine.swift; sourceTree = "<group>"; };
		F1000012 /* KaonaLiveActivityAttributes.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = Shared/KaonaLiveActivityAttributes.swift; sourceTree = "<group>"; };
		F1000013 /* KaonaLocalModelManager.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = KaonaSpeechApp/KaonaLocalModelManager.swift; sourceTree = "<group>"; };
		F1000014 /* KaonaSmartReplyEngine.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = KaonaSpeechKeyboard/KaonaSmartReplyEngine.swift; sourceTree = "<group>"; };
		F1000015 /* KaonaWidgetsBundle.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = KaonaSpeechWidgets/KaonaWidgetsBundle.swift; sourceTree = "<group>"; };
		F1000016 /* Info.plist */ = {isa = PBXFileReference; lastKnownFileType = text.plist.xml; path = KaonaSpeechWidgets/Info.plist; sourceTree = "<group>"; };
		F1000017 /* ShareViewController.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = KaonaSpeechShareExtension/ShareViewController.swift; sourceTree = "<group>"; };
		F1000018 /* Info.plist */ = {isa = PBXFileReference; lastKnownFileType = text.plist.xml; path = KaonaSpeechShareExtension/Info.plist; sourceTree = "<group>"; };
		F1000019 /* KaonaSpeechWatchApp.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = KaonaSpeechWatch/KaonaSpeechWatchApp.swift; sourceTree = "<group>"; };
		F1000020 /* Info.plist */ = {isa = PBXFileReference; lastKnownFileType = text.plist.xml; path = KaonaSpeechWatch/Info.plist; sourceTree = "<group>"; };
		F1000099 /* Kaona.xcconfig */ = {isa = PBXFileReference; lastKnownFileType = text.xcconfig; path = Config/Kaona.xcconfig; sourceTree = "<group>"; };
		F1000021 /* KaonaAssistantAgent.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = KaonaSpeechApp/KaonaAssistantAgent.swift; sourceTree = "<group>"; };
		F1000022 /* KaonaTranslateStudio.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = KaonaSpeechApp/KaonaTranslateStudio.swift; sourceTree = "<group>"; };
		F1000036 /* KaonaOfflineTranslation.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = KaonaSpeechApp/KaonaOfflineTranslation.swift; sourceTree = "<group>"; };
		F1000023 /* KaonaConferenceStudio.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = KaonaSpeechApp/KaonaConferenceStudio.swift; sourceTree = "<group>"; };
		F1000024 /* KaonaPogoSearchCatalog.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = Shared/KaonaPogoSearchCatalog.swift; sourceTree = "<group>"; };
		F1000025 /* KaonaPogoVectorIcons.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = Shared/KaonaPogoVectorIcons.swift; sourceTree = "<group>"; };
		F1000026 /* KaonaMemoryEngine.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = Shared/KaonaMemoryEngine.swift; sourceTree = "<group>"; };
		F1000027 /* KaonaEmojiCatalog.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = Shared/KaonaEmojiCatalog.swift; sourceTree = "<group>"; };
		F1000028 /* KaonaCalendarRemindersBridge.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = Shared/KaonaCalendarRemindersBridge.swift; sourceTree = "<group>"; };
		F1000029 /* KaonaPromptArchitectStudio.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = KaonaSpeechApp/KaonaPromptArchitectStudio.swift; sourceTree = "<group>"; };
		F1000030 /* KaonaClipboardVaultStore.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = Shared/KaonaClipboardVaultStore.swift; sourceTree = "<group>"; };
		F1000031 /* KaonaDirectKeyboardDictationEngine.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = KaonaSpeechKeyboard/KaonaDirectKeyboardDictationEngine.swift; sourceTree = "<group>"; };
		F1000037 /* KaonaGeminiRequest.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = Shared/KaonaGeminiRequest.swift; sourceTree = "<group>"; };
		F1000038 /* KaonaNetworkGate.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = Shared/KaonaNetworkGate.swift; sourceTree = "<group>"; };
		F1000032 /* PrivacyInfo.xcprivacy */ = {isa = PBXFileReference; lastKnownFileType = text.xml; path = KaonaSpeechApp/PrivacyInfo.xcprivacy; sourceTree = "<group>"; };
		F1000033 /* PrivacyInfo.xcprivacy */ = {isa = PBXFileReference; lastKnownFileType = text.xml; path = KaonaSpeechKeyboard/PrivacyInfo.xcprivacy; sourceTree = "<group>"; };
		F1000034 /* PrivacyInfo.xcprivacy */ = {isa = PBXFileReference; lastKnownFileType = text.xml; path = KaonaSpeechWidgets/PrivacyInfo.xcprivacy; sourceTree = "<group>"; };
		F1000035 /* PrivacyInfo.xcprivacy */ = {isa = PBXFileReference; lastKnownFileType = text.xml; path = KaonaSpeechShareExtension/PrivacyInfo.xcprivacy; sourceTree = "<group>"; };
		P1000001 /* KaonaSpeechApp.app */ = {isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = KaonaSpeechApp.app; sourceTree = BUILT_PRODUCTS_DIR; };
		P1000002 /* KaonaSpeechKeyboard.appex */ = {isa = PBXFileReference; explicitFileType = "wrapper.app-extension"; includeInIndex = 0; path = KaonaSpeechKeyboard.appex; sourceTree = BUILT_PRODUCTS_DIR; };
		P1000003 /* KaonaSpeechWidgets.appex */ = {isa = PBXFileReference; explicitFileType = "wrapper.app-extension"; includeInIndex = 0; path = KaonaSpeechWidgets.appex; sourceTree = BUILT_PRODUCTS_DIR; };
		P1000004 /* KaonaSpeechShareExtension.appex */ = {isa = PBXFileReference; explicitFileType = "wrapper.app-extension"; includeInIndex = 0; path = KaonaSpeechShareExtension.appex; sourceTree = BUILT_PRODUCTS_DIR; };
		P1000005 /* KaonaSpeechWatch.app */ = {isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = KaonaSpeechWatch.app; sourceTree = BUILT_PRODUCTS_DIR; };
/* End PBXFileReference section */

/* Begin PBXFrameworksBuildPhase section */
		FW100001 /* Frameworks */ = {
			isa = PBXFrameworksBuildPhase;
			buildActionMask = 2147483647;
			files = (
			);
			runOnlyForDeploymentPostprocessing = 0;
		};
		FW100002 /* Frameworks */ = {
			isa = PBXFrameworksBuildPhase;
			buildActionMask = 2147483647;
			files = (
			);
			runOnlyForDeploymentPostprocessing = 0;
		};
		FW100003 /* Frameworks */ = {
			isa = PBXFrameworksBuildPhase;
			buildActionMask = 2147483647;
			files = (
			);
			runOnlyForDeploymentPostprocessing = 0;
		};
		FW100004 /* Frameworks */ = {
			isa = PBXFrameworksBuildPhase;
			buildActionMask = 2147483647;
			files = (
			);
			runOnlyForDeploymentPostprocessing = 0;
		};
		FW100005 /* Frameworks */ = {
			isa = PBXFrameworksBuildPhase;
			buildActionMask = 2147483647;
			files = (
			);
			runOnlyForDeploymentPostprocessing = 0;
		};
/* End PBXFrameworksBuildPhase section */

/* Begin PBXGroup section */
		G1000001 = {
			isa = PBXGroup;
			children = (
				F1000001 /* KaonaSharedConfig.swift */,
				F1000037 /* KaonaGeminiRequest.swift */,
				F1000038 /* KaonaNetworkGate.swift */,
				F1000009 /* KaonaLocalization.swift */,
				F1000025 /* KaonaPogoVectorIcons.swift */,
				F1000024 /* KaonaPogoSearchCatalog.swift */,
				F1000026 /* KaonaMemoryEngine.swift */,
				F1000027 /* KaonaEmojiCatalog.swift */,
				F1000028 /* KaonaCalendarRemindersBridge.swift */,
				F1000030 /* KaonaClipboardVaultStore.swift */,
				F1000010 /* KaonaIdClient.swift */,
				F1000012 /* KaonaLiveActivityAttributes.swift */,
				F1000013 /* KaonaLocalModelManager.swift */,
				F1000021 /* KaonaAssistantAgent.swift */,
				F1000022 /* KaonaTranslateStudio.swift */,
				F1000036 /* KaonaOfflineTranslation.swift */,
				F1000023 /* KaonaConferenceStudio.swift */,
				F1000029 /* KaonaPromptArchitectStudio.swift */,
				F1000002 /* FlowAudioDaemon.swift */,
				F1000003 /* KaonaSpeechApp.swift */,
				F1000011 /* KaonaFrenchTypingEngine.swift */,
				F1000014 /* KaonaSmartReplyEngine.swift */,
				F1000031 /* KaonaDirectKeyboardDictationEngine.swift */,
				F1000004 /* KeyboardViewController.swift */,
				F1000015 /* KaonaWidgetsBundle.swift */,
				F1000017 /* ShareViewController.swift */,
				F1000019 /* KaonaSpeechWatchApp.swift */,
				F1000005 /* Assets.xcassets */,
				F1000006 /* Info.plist */,
				F1000007 /* Info.plist */,
				F1000016 /* Info.plist */,
				F1000018 /* Info.plist */,
				F1000020 /* Info.plist */,
				F1000099 /* Kaona.xcconfig */,
				F1000032 /* PrivacyInfo.xcprivacy */,
				F1000033 /* PrivacyInfo.xcprivacy */,
				F1000034 /* PrivacyInfo.xcprivacy */,
				F1000035 /* PrivacyInfo.xcprivacy */,
				F1000008 /* KaonaSpeech.entitlements */,
				G1000002 /* Products */,
			);
			sourceTree = "<group>";
		};
		G1000002 /* Products */ = {
			isa = PBXGroup;
			children = (
				P1000001 /* KaonaSpeechApp.app */,
				P1000002 /* KaonaSpeechKeyboard.appex */,
				P1000003 /* KaonaSpeechWidgets.appex */,
				P1000004 /* KaonaSpeechShareExtension.appex */,
				P1000005 /* KaonaSpeechWatch.app */,
			);
			name = Products;
			sourceTree = "<group>";
		};
/* End PBXGroup section */

/* Begin PBXNativeTarget section */
		T1000001 /* KaonaSpeechApp */ = {
			isa = PBXNativeTarget;
			buildConfigurationList = CL100001 /* Build configuration list for PBXNativeTarget "KaonaSpeechApp" */;
			buildPhases = (
				SP100001 /* Sources */,
				FW100001 /* Frameworks */,
				RP100001 /* Resources */,
				E1000001 /* Embed App Extensions */,
			);
			buildRules = (
			);
			dependencies = (
				D1000001 /* PBXTargetDependency */,
				D1000002 /* PBXTargetDependency */,
				D1000003 /* PBXTargetDependency */,
			);
			name = KaonaSpeechApp;
			productName = KaonaSpeechApp;
			productReference = P1000001 /* KaonaSpeechApp.app */;
			productType = "com.apple.product-type.application";
		};
		T1000002 /* KaonaSpeechKeyboard */ = {
			isa = PBXNativeTarget;
			buildConfigurationList = CL100002 /* Build configuration list for PBXNativeTarget "KaonaSpeechKeyboard" */;
			buildPhases = (
				SP100002 /* Sources */,
				FW100002 /* Frameworks */,
				RP100002 /* Resources */,
			);
			buildRules = (
			);
			dependencies = (
			);
			name = KaonaSpeechKeyboard;
			productName = KaonaSpeechKeyboard;
			productReference = P1000002 /* KaonaSpeechKeyboard.appex */;
			productType = "com.apple.product-type.app-extension";
		};
		T1000003 /* KaonaSpeechWidgets */ = {
			isa = PBXNativeTarget;
			buildConfigurationList = CL100003 /* Build configuration list for PBXNativeTarget "KaonaSpeechWidgets" */;
			buildPhases = (
				SP100003 /* Sources */,
				FW100003 /* Frameworks */,
				RP100003 /* Resources */,
			);
			buildRules = (
			);
			dependencies = (
			);
			name = KaonaSpeechWidgets;
			productName = KaonaSpeechWidgets;
			productReference = P1000003 /* KaonaSpeechWidgets.appex */;
			productType = "com.apple.product-type.app-extension";
		};
		T1000004 /* KaonaSpeechShareExtension */ = {
			isa = PBXNativeTarget;
			buildConfigurationList = CL100004 /* Build configuration list for PBXNativeTarget "KaonaSpeechShareExtension" */;
			buildPhases = (
				SP100004 /* Sources */,
				FW100004 /* Frameworks */,
				RP100004 /* Resources */,
			);
			buildRules = (
			);
			dependencies = (
			);
			name = KaonaSpeechShareExtension;
			productName = KaonaSpeechShareExtension;
			productReference = P1000004 /* KaonaSpeechShareExtension.appex */;
			productType = "com.apple.product-type.app-extension";
		};
		T1000005 /* KaonaSpeechWatch */ = {
			isa = PBXNativeTarget;
			buildConfigurationList = CL100005 /* Build configuration list for PBXNativeTarget "KaonaSpeechWatch" */;
			buildPhases = (
				SP100005 /* Sources */,
				FW100005 /* Frameworks */,
				RP100005 /* Resources */,
			);
			buildRules = (
			);
			dependencies = (
			);
			name = KaonaSpeechWatch;
			productName = KaonaSpeechWatch;
			productReference = P1000005 /* KaonaSpeechWatch.app */;
			productType = "com.apple.product-type.application";
		};
/* End PBXNativeTarget section */

/* Begin PBXProject section */
		R1000001 /* Project object */ = {
			isa = PBXProject;
			attributes = {
				BuildIndependentTargetsInParallel = 1;
				LastSwiftUpdateCheck = 1600;
				LastUpgradeCheck = 1600;
			};
			buildConfigurationList = CL100000 /* Build configuration list for PBXProject "KaonaSpeech" */;
			compatibilityVersion = "Xcode 14.0";
			developmentRegion = en;
			hasScannedForEncodings = 0;
			knownRegions = (
				en,
				fr,
				es,
				de,
				it,
				pt,
				nl,
				pl,
				tr,
				ru,
				sv,
				ja,
				ko,
				zh,
				ar,
				Base,
			);
			mainGroup = G1000001;
			productRefGroup = G1000002 /* Products */;
			projectDirPath = "";
			projectRoot = "";
			targets = (
				T1000001 /* KaonaSpeechApp */,
				T1000002 /* KaonaSpeechKeyboard */,
				T1000003 /* KaonaSpeechWidgets */,
				T1000004 /* KaonaSpeechShareExtension */,
				T1000005 /* KaonaSpeechWatch */,
			);
		};
/* End PBXProject section */

/* Begin PBXResourcesBuildPhase section */
		RP100001 /* Resources */ = {
			isa = PBXResourcesBuildPhase;
			buildActionMask = 2147483647;
			files = (
				A1000004 /* Assets.xcassets in Resources (App) */,
				A1000046 /* PrivacyInfo.xcprivacy in Resources (App) */,
			);
			runOnlyForDeploymentPostprocessing = 0;
		};
		RP100002 /* Resources */ = {
			isa = PBXResourcesBuildPhase;
			buildActionMask = 2147483647;
			files = (
				A1000007 /* Assets.xcassets in Resources (Keyboard) */,
				A1000047 /* PrivacyInfo.xcprivacy in Resources (Keyboard) */,
			);
			runOnlyForDeploymentPostprocessing = 0;
		};
		RP100003 /* Resources */ = {
			isa = PBXResourcesBuildPhase;
			buildActionMask = 2147483647;
			files = (
				A1000020 /* Assets.xcassets in Resources (Widgets) */,
				A1000048 /* PrivacyInfo.xcprivacy in Resources (Widgets) */,
			);
			runOnlyForDeploymentPostprocessing = 0;
		};
		RP100004 /* Resources */ = {
			isa = PBXResourcesBuildPhase;
			buildActionMask = 2147483647;
			files = (
				A1000025 /* Assets.xcassets in Resources (Share) */,
				A1000049 /* PrivacyInfo.xcprivacy in Resources (Share) */,
			);
			runOnlyForDeploymentPostprocessing = 0;
		};
		RP100005 /* Resources */ = {
			isa = PBXResourcesBuildPhase;
			buildActionMask = 2147483647;
			files = (
			);
			runOnlyForDeploymentPostprocessing = 0;
		};
/* End PBXResourcesBuildPhase section */

/* Begin PBXSourcesBuildPhase section */
		SP100001 /* Sources */ = {
			isa = PBXSourcesBuildPhase;
			buildActionMask = 2147483647;
			files = (
				A1000054 /* KaonaGeminiRequest.swift in Sources (App) */,
				A1000050 /* KaonaNetworkGate.swift in Sources (App) */,
				A1000001 /* KaonaSharedConfig.swift in Sources (App) */,
				A1000009 /* KaonaLocalization.swift in Sources (App) */,
				A1000034 /* KaonaPogoVectorIcons.swift in Sources (App) */,
				A1000032 /* KaonaPogoSearchCatalog.swift in Sources (App) */,
				A1000036 /* KaonaMemoryEngine.swift in Sources (App) */,
				A1000038 /* KaonaEmojiCatalog.swift in Sources (App) */,
				A1000040 /* KaonaCalendarRemindersBridge.swift in Sources (App) */,
				A1000043 /* KaonaClipboardVaultStore.swift in Sources (App) */,
				A1000011 /* KaonaIdClient.swift in Sources (App) */,
				A1000013 /* KaonaLiveActivityAttributes.swift in Sources (App) */,
				A1000014 /* KaonaLocalModelManager.swift in Sources (App) */,
				A1000028 /* KaonaAssistantAgent.swift in Sources (App) */,
				A1000029 /* KaonaTranslateStudio.swift in Sources (App) */,
				A100004A /* KaonaOfflineTranslation.swift in Sources (App) */,
				A1000030 /* KaonaConferenceStudio.swift in Sources (App) */,
				A1000041 /* KaonaPromptArchitectStudio.swift in Sources (App) */,
				A1000002 /* FlowAudioDaemon.swift in Sources (App) */,
				A1000003 /* KaonaSpeechApp.swift in Sources (App) */,
			);
			runOnlyForDeploymentPostprocessing = 0;
		};
		SP100002 /* Sources */ = {
			isa = PBXSourcesBuildPhase;
			buildActionMask = 2147483647;
			files = (
				A1000055 /* KaonaGeminiRequest.swift in Sources (Keyboard) */,
				A1000051 /* KaonaNetworkGate.swift in Sources (Keyboard) */,
				A1000005 /* KaonaSharedConfig.swift in Sources (Keyboard) */,
				A1000010 /* KaonaLocalization.swift in Sources (Keyboard) */,
				A1000035 /* KaonaPogoVectorIcons.swift in Sources (Keyboard) */,
				A1000033 /* KaonaPogoSearchCatalog.swift in Sources (Keyboard) */,
				A1000037 /* KaonaMemoryEngine.swift in Sources (Keyboard) */,
				A1000042 /* KaonaIdClient.swift in Sources (Keyboard) */,
				A1000044 /* KaonaClipboardVaultStore.swift in Sources (Keyboard) */,
				A1000039 /* KaonaEmojiCatalog.swift in Sources (Keyboard) */,
				A1000031 /* KaonaLiveActivityAttributes.swift in Sources (Keyboard) */,
				A1000012 /* KaonaFrenchTypingEngine.swift in Sources (Keyboard) */,
				A1000015 /* KaonaSmartReplyEngine.swift in Sources (Keyboard) */,
				A1000045 /* KaonaDirectKeyboardDictationEngine.swift in Sources (Keyboard) */,
				A1000006 /* KeyboardViewController.swift in Sources (Keyboard) */,
			);
			runOnlyForDeploymentPostprocessing = 0;
		};
		SP100003 /* Sources */ = {
			isa = PBXSourcesBuildPhase;
			buildActionMask = 2147483647;
			files = (
				A1000052 /* KaonaNetworkGate.swift in Sources (Widgets) */,
				A1000016 /* KaonaSharedConfig.swift in Sources (Widgets) */,
				A1000017 /* KaonaLocalization.swift in Sources (Widgets) */,
				A1000018 /* KaonaLiveActivityAttributes.swift in Sources (Widgets) */,
				A1000019 /* KaonaWidgetsBundle.swift in Sources (Widgets) */,
			);
			runOnlyForDeploymentPostprocessing = 0;
		};
		SP100004 /* Sources */ = {
			isa = PBXSourcesBuildPhase;
			buildActionMask = 2147483647;
			files = (
				A1000056 /* KaonaGeminiRequest.swift in Sources (Share) */,
				A1000053 /* KaonaNetworkGate.swift in Sources (Share) */,
				A1000022 /* KaonaSharedConfig.swift in Sources (Share) */,
				A1000023 /* KaonaLocalization.swift in Sources (Share) */,
				A1000024 /* ShareViewController.swift in Sources (Share) */,
			);
			runOnlyForDeploymentPostprocessing = 0;
		};
		SP100005 /* Sources */ = {
			isa = PBXSourcesBuildPhase;
			buildActionMask = 2147483647;
			files = (
				A1000057 /* KaonaGeminiRequest.swift in Sources (Watch) */,
				A1000027 /* KaonaSpeechWatchApp.swift in Sources (Watch) */,
			);
			runOnlyForDeploymentPostprocessing = 0;
		};
/* End PBXSourcesBuildPhase section */

/* Begin PBXTargetDependency section */
		D1000001 /* PBXTargetDependency */ = {
			isa = PBXTargetDependency;
			target = T1000002 /* KaonaSpeechKeyboard */;
			targetProxy = C1000001 /* PBXContainerItemProxy */;
		};
		D1000002 /* PBXTargetDependency */ = {
			isa = PBXTargetDependency;
			target = T1000003 /* KaonaSpeechWidgets */;
			targetProxy = C1000002 /* PBXContainerItemProxy */;
		};
		D1000003 /* PBXTargetDependency */ = {
			isa = PBXTargetDependency;
			target = T1000004 /* KaonaSpeechShareExtension */;
			targetProxy = C1000003 /* PBXContainerItemProxy */;
		};
/* End PBXTargetDependency section */

/* Begin XCBuildConfiguration section */
		BC100000 /* Debug */ = {
			isa = XCBuildConfiguration;
			baseConfigurationReference = F1000099 /* Kaona.xcconfig */;
			buildSettings = {
				ALWAYS_SEARCH_USER_PATHS = NO;
				CLANG_ENABLE_MODULES = YES;
				CLANG_ENABLE_OBJC_ARC = YES;
				IPHONEOS_DEPLOYMENT_TARGET = 17.0;
				SDKROOT = iphoneos;
				SWIFT_VERSION = 5.0;
			};
			name = Debug;
		};
		BC100001 /* Release */ = {
			isa = XCBuildConfiguration;
			baseConfigurationReference = F1000099 /* Kaona.xcconfig */;
			buildSettings = {
				ALWAYS_SEARCH_USER_PATHS = NO;
				CLANG_ENABLE_MODULES = YES;
				CLANG_ENABLE_OBJC_ARC = YES;
				IPHONEOS_DEPLOYMENT_TARGET = 17.0;
				SDKROOT = iphoneos;
				SWIFT_COMPILATION_MODE = wholemodule;
				SWIFT_VERSION = 5.0;
			};
			name = Release;
		};
		BC100002 /* Debug (App) */ = {
			isa = XCBuildConfiguration;
			buildSettings = {
				ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;
				CODE_SIGN_ENTITLEMENTS = KaonaSpeech.entitlements;
				CODE_SIGN_STYLE = Automatic;
				CURRENT_PROJECT_VERSION = 45;
				DEVELOPMENT_TEAM = P5XGV7D886;
				INFOPLIST_FILE = KaonaSpeechApp/Info.plist;
				LD_RUNPATH_SEARCH_PATHS = (
					"$(inherited)",
					"@executable_path/Frameworks",
				);
				MARKETING_VERSION = 3.10.1;
				PRODUCT_BUNDLE_IDENTIFIER = fr.lucasmoreau.kaonaspeech;
				PRODUCT_NAME = "$(TARGET_NAME)";
				SWIFT_ACTIVE_COMPILATION_CONDITIONS = KAONA_MAIN_APP;
				SWIFT_EMIT_LOC_STRINGS = YES;
				TARGETED_DEVICE_FAMILY = 1;
			};
			name = Debug;
		};
		BC100003 /* Release (App) */ = {
			isa = XCBuildConfiguration;
			buildSettings = {
				ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;
				CODE_SIGN_ENTITLEMENTS = KaonaSpeech.entitlements;
				CODE_SIGN_STYLE = Automatic;
				CURRENT_PROJECT_VERSION = 45;
				DEVELOPMENT_TEAM = P5XGV7D886;
				INFOPLIST_FILE = KaonaSpeechApp/Info.plist;
				LD_RUNPATH_SEARCH_PATHS = (
					"$(inherited)",
					"@executable_path/Frameworks",
				);
				MARKETING_VERSION = 3.10.1;
				PRODUCT_BUNDLE_IDENTIFIER = fr.lucasmoreau.kaonaspeech;
				PRODUCT_NAME = "$(TARGET_NAME)";
				SWIFT_ACTIVE_COMPILATION_CONDITIONS = "KAONA_MAIN_APP KAONA_APP_STORE";
				SWIFT_EMIT_LOC_STRINGS = YES;
				TARGETED_DEVICE_FAMILY = 1;
			};
			name = Release;
		};
		BC100004 /* Debug (Keyboard) */ = {
			isa = XCBuildConfiguration;
			buildSettings = {
				CODE_SIGN_ENTITLEMENTS = KaonaSpeech.entitlements;
				CODE_SIGN_STYLE = Automatic;
				CURRENT_PROJECT_VERSION = 45;
				DEVELOPMENT_TEAM = P5XGV7D886;
				INFOPLIST_FILE = KaonaSpeechKeyboard/Info.plist;
				LD_RUNPATH_SEARCH_PATHS = (
					"$(inherited)",
					"@executable_path/Frameworks",
					"@executable_path/../../Frameworks",
				);
				MARKETING_VERSION = 3.10.1;
				PRODUCT_BUNDLE_IDENTIFIER = fr.lucasmoreau.kaonaspeech.keyboard;
				PRODUCT_NAME = "$(TARGET_NAME)";
				SKIP_INSTALL = YES;
				SWIFT_EMIT_LOC_STRINGS = YES;
				TARGETED_DEVICE_FAMILY = 1;
			};
			name = Debug;
		};
		BC100005 /* Release (Keyboard) */ = {
			isa = XCBuildConfiguration;
			buildSettings = {
				CODE_SIGN_ENTITLEMENTS = KaonaSpeech.entitlements;
				CODE_SIGN_STYLE = Automatic;
				CURRENT_PROJECT_VERSION = 45;
				DEVELOPMENT_TEAM = P5XGV7D886;
				INFOPLIST_FILE = KaonaSpeechKeyboard/Info.plist;
				LD_RUNPATH_SEARCH_PATHS = (
					"$(inherited)",
					"@executable_path/Frameworks",
					"@executable_path/../../Frameworks",
				);
				MARKETING_VERSION = 3.10.1;
				PRODUCT_BUNDLE_IDENTIFIER = fr.lucasmoreau.kaonaspeech.keyboard;
				PRODUCT_NAME = "$(TARGET_NAME)";
				SKIP_INSTALL = YES;
				SWIFT_ACTIVE_COMPILATION_CONDITIONS = KAONA_APP_STORE;
				SWIFT_EMIT_LOC_STRINGS = YES;
				TARGETED_DEVICE_FAMILY = 1;
			};
			name = Release;
		};
		BC100006 /* Debug (Widgets) */ = {
			isa = XCBuildConfiguration;
			buildSettings = {
				CODE_SIGN_ENTITLEMENTS = KaonaSpeech.entitlements;
				CODE_SIGN_STYLE = Automatic;
				CURRENT_PROJECT_VERSION = 45;
				DEVELOPMENT_TEAM = P5XGV7D886;
				INFOPLIST_FILE = KaonaSpeechWidgets/Info.plist;
				LD_RUNPATH_SEARCH_PATHS = (
					"$(inherited)",
					"@executable_path/Frameworks",
					"@executable_path/../../Frameworks",
				);
				MARKETING_VERSION = 3.10.1;
				PRODUCT_BUNDLE_IDENTIFIER = fr.lucasmoreau.kaonaspeech.widgets;
				PRODUCT_NAME = "$(TARGET_NAME)";
				SKIP_INSTALL = YES;
				SWIFT_EMIT_LOC_STRINGS = YES;
				TARGETED_DEVICE_FAMILY = 1;
			};
			name = Debug;
		};
		BC100007 /* Release (Widgets) */ = {
			isa = XCBuildConfiguration;
			buildSettings = {
				CODE_SIGN_ENTITLEMENTS = KaonaSpeech.entitlements;
				CODE_SIGN_STYLE = Automatic;
				CURRENT_PROJECT_VERSION = 45;
				DEVELOPMENT_TEAM = P5XGV7D886;
				INFOPLIST_FILE = KaonaSpeechWidgets/Info.plist;
				LD_RUNPATH_SEARCH_PATHS = (
					"$(inherited)",
					"@executable_path/Frameworks",
					"@executable_path/../../Frameworks",
				);
				MARKETING_VERSION = 3.10.1;
				PRODUCT_BUNDLE_IDENTIFIER = fr.lucasmoreau.kaonaspeech.widgets;
				PRODUCT_NAME = "$(TARGET_NAME)";
				SKIP_INSTALL = YES;
				SWIFT_ACTIVE_COMPILATION_CONDITIONS = KAONA_APP_STORE;
				SWIFT_EMIT_LOC_STRINGS = YES;
				TARGETED_DEVICE_FAMILY = 1;
			};
			name = Release;
		};
		BC100008 /* Debug (Share) */ = {
			isa = XCBuildConfiguration;
			buildSettings = {
				CODE_SIGN_ENTITLEMENTS = KaonaSpeech.entitlements;
				CODE_SIGN_STYLE = Automatic;
				CURRENT_PROJECT_VERSION = 45;
				DEVELOPMENT_TEAM = P5XGV7D886;
				INFOPLIST_FILE = KaonaSpeechShareExtension/Info.plist;
				LD_RUNPATH_SEARCH_PATHS = (
					"$(inherited)",
					"@executable_path/Frameworks",
					"@executable_path/../../Frameworks",
				);
				MARKETING_VERSION = 3.10.1;
				PRODUCT_BUNDLE_IDENTIFIER = fr.lucasmoreau.kaonaspeech.share;
				PRODUCT_NAME = "$(TARGET_NAME)";
				SKIP_INSTALL = YES;
				SWIFT_EMIT_LOC_STRINGS = YES;
				TARGETED_DEVICE_FAMILY = 1;
			};
			name = Debug;
		};
		BC100009 /* Release (Share) */ = {
			isa = XCBuildConfiguration;
			buildSettings = {
				CODE_SIGN_ENTITLEMENTS = KaonaSpeech.entitlements;
				CODE_SIGN_STYLE = Automatic;
				CURRENT_PROJECT_VERSION = 45;
				DEVELOPMENT_TEAM = P5XGV7D886;
				INFOPLIST_FILE = KaonaSpeechShareExtension/Info.plist;
				LD_RUNPATH_SEARCH_PATHS = (
					"$(inherited)",
					"@executable_path/Frameworks",
					"@executable_path/../../Frameworks",
				);
				MARKETING_VERSION = 3.10.1;
				PRODUCT_BUNDLE_IDENTIFIER = fr.lucasmoreau.kaonaspeech.share;
				PRODUCT_NAME = "$(TARGET_NAME)";
				SKIP_INSTALL = YES;
				SWIFT_ACTIVE_COMPILATION_CONDITIONS = KAONA_APP_STORE;
				SWIFT_EMIT_LOC_STRINGS = YES;
				TARGETED_DEVICE_FAMILY = 1;
			};
			name = Release;
		};
		BC100010 /* Debug (Watch) */ = {
			isa = XCBuildConfiguration;
			buildSettings = {
				CODE_SIGN_ENTITLEMENTS = KaonaSpeech.entitlements;
				CODE_SIGN_STYLE = Automatic;
				CURRENT_PROJECT_VERSION = 45;
				DEVELOPMENT_TEAM = P5XGV7D886;
				INFOPLIST_FILE = KaonaSpeechWatch/Info.plist;
				LD_RUNPATH_SEARCH_PATHS = (
					"$(inherited)",
					"@executable_path/Frameworks",
				);
				MARKETING_VERSION = 3.10.1;
				PRODUCT_BUNDLE_IDENTIFIER = fr.lucasmoreau.kaonaspeech.watchkitapp;
				PRODUCT_NAME = "$(TARGET_NAME)";
				SDKROOT = watchos;
				SKIP_INSTALL = YES;
				SWIFT_EMIT_LOC_STRINGS = YES;
				TARGETED_DEVICE_FAMILY = 4;
				WATCHOS_DEPLOYMENT_TARGET = 10.0;
			};
			name = Debug;
		};
		BC100011 /* Release (Watch) */ = {
			isa = XCBuildConfiguration;
			buildSettings = {
				CODE_SIGN_ENTITLEMENTS = KaonaSpeech.entitlements;
				CODE_SIGN_STYLE = Automatic;
				CURRENT_PROJECT_VERSION = 45;
				DEVELOPMENT_TEAM = P5XGV7D886;
				INFOPLIST_FILE = KaonaSpeechWatch/Info.plist;
				LD_RUNPATH_SEARCH_PATHS = (
					"$(inherited)",
					"@executable_path/Frameworks",
				);
				MARKETING_VERSION = 3.10.1;
				PRODUCT_BUNDLE_IDENTIFIER = fr.lucasmoreau.kaonaspeech.watchkitapp;
				PRODUCT_NAME = "$(TARGET_NAME)";
				SDKROOT = watchos;
				SKIP_INSTALL = YES;
				SWIFT_EMIT_LOC_STRINGS = YES;
				TARGETED_DEVICE_FAMILY = 4;
				WATCHOS_DEPLOYMENT_TARGET = 10.0;
			};
			name = Release;
		};
/* End XCBuildConfiguration section */

/* Begin XCConfigurationList section */
		CL100000 /* Build configuration list for PBXProject "KaonaSpeech" */ = {
			isa = XCConfigurationList;
			buildConfigurations = (
				BC100000 /* Debug */,
				BC100001 /* Release */,
			);
			defaultConfigurationIsVisible = 0;
			defaultConfigurationName = Release;
		};
		CL100001 /* Build configuration list for PBXNativeTarget "KaonaSpeechApp" */ = {
			isa = XCConfigurationList;
			buildConfigurations = (
				BC100002 /* Debug (App) */,
				BC100003 /* Release (App) */,
			);
			defaultConfigurationIsVisible = 0;
			defaultConfigurationName = Release;
		};
		CL100002 /* Build configuration list for PBXNativeTarget "KaonaSpeechKeyboard" */ = {
			isa = XCConfigurationList;
			buildConfigurations = (
				BC100004 /* Debug (Keyboard) */,
				BC100005 /* Release (Keyboard) */,
			);
			defaultConfigurationIsVisible = 0;
			defaultConfigurationName = Release;
		};
		CL100003 /* Build configuration list for PBXNativeTarget "KaonaSpeechWidgets" */ = {
			isa = XCConfigurationList;
			buildConfigurations = (
				BC100006 /* Debug (Widgets) */,
				BC100007 /* Release (Widgets) */,
			);
			defaultConfigurationIsVisible = 0;
			defaultConfigurationName = Release;
		};
		CL100004 /* Build configuration list for PBXNativeTarget "KaonaSpeechShareExtension" */ = {
			isa = XCConfigurationList;
			buildConfigurations = (
				BC100008 /* Debug (Share) */,
				BC100009 /* Release (Share) */,
			);
			defaultConfigurationIsVisible = 0;
			defaultConfigurationName = Release;
		};
		CL100005 /* Build configuration list for PBXNativeTarget "KaonaSpeechWatch" */ = {
			isa = XCConfigurationList;
			buildConfigurations = (
				BC100010 /* Debug (Watch) */,
				BC100011 /* Release (Watch) */,
			);
			defaultConfigurationIsVisible = 0;
			defaultConfigurationName = Release;
		};
/* End XCConfigurationList section */
	};
	rootObject = R1000001 /* Project object */;
}
"""

XCODEPROJ.joinpath("project.pbxproj").write_text(pbxproj, encoding="utf-8")
print(f"Generated {XCODEPROJ}")
