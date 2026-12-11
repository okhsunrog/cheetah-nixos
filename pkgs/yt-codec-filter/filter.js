// Codecs to hide: AV1 (no BigOcean driver: software only) and, until s5p-mfc takes Chromium's
// per-NAL H.264 buffers, H.264. What is left for YouTube is VP9, which the MFC decodes.
(() => {
  const hidden = /\b(av01|avc1|avc3)\b/i;
  const veto = (type) => typeof type === 'string' && hidden.test(type);
  const wrapStatic = (cls) => {
    if (!cls || !cls.isTypeSupported) return;
    const orig = cls.isTypeSupported;
    cls.isTypeSupported = function (type) { return veto(type) ? false : orig.call(this, type); };
  };
  wrapStatic(window.MediaSource);
  wrapStatic(window.ManagedMediaSource);
  const canPlay = HTMLMediaElement.prototype.canPlayType;
  HTMLMediaElement.prototype.canPlayType = function (type) { return veto(type) ? '' : canPlay.call(this, type); };
  const mc = navigator.mediaCapabilities;
  if (mc && mc.decodingInfo) {
    const info = mc.decodingInfo.bind(mc);
    mc.decodingInfo = (cfg) => (cfg && cfg.video && veto(cfg.video.contentType))
      ? Promise.resolve({ supported: false, smooth: false, powerEfficient: false })
      : info(cfg);
  }
})();
