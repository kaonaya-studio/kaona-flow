import React from "react";
import { FloatingPill } from "./components/FloatingPill";
import { Dashboard } from "./components/Dashboard";
import { VisionOverlay } from "./components/VisionOverlay";
import { ReplyPopupWindow } from "./components/ReplyPopupWindow";
import { I18nProvider } from "./i18n/I18nContext";

export const App: React.FC = () => {
  const params = new URLSearchParams(window.location.search);
  const windowType = params.get("window") || "dashboard";

  if (windowType === "pill") {
    document.title = "KaonaSpeechPillOverlay";
    return (
      <I18nProvider>
        <FloatingPill />
      </I18nProvider>
    );
  }

  if (windowType === "vision") {
    document.title = "KaonaSpeechVisionOverlay";
    return (
      <I18nProvider>
        <VisionOverlay />
      </I18nProvider>
    );
  }

  if (windowType === "reply") {
    document.title = "Kaona Flow";
    return (
      <I18nProvider>
        <ReplyPopupWindow />
      </I18nProvider>
    );
  }

  document.title = "Kaona Flow";
  return (
    <I18nProvider>
      <Dashboard />
    </I18nProvider>
  );
};
