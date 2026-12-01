navigator.mediaDevices.getUserMedia({ audio: true })
  .then((s) => {
    s.getTracks().forEach((t) => t.stop());
    document.getElementById("msg").textContent = "Done. You can close this tab and start transcribing.";
    setTimeout(() => window.close(), 1500);
  })
  .catch((e) => {
    document.getElementById("msg").textContent =
      "Microphone access was blocked (" + e.name + "). Allow it via the icon in the address bar, then reload this page.";
  });
