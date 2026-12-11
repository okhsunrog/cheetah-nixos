// Codecs to hide: AV1 (no BigOcean driver: software only). YouTube then serves VP9 (up to 4K;
// the MFC takes up to 4096x2304) or H.264, both decoded by the MFC.
(() => {
  const hidden = /\bav01\b/i;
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
