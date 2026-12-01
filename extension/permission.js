const msg = document.getElementById("msg");
const retry = document.getElementById("retry");
const close = document.getElementById("close");

function explain(e) {
  switch (e && e.name) {
    case "NotAllowedError":
    case "SecurityError":
      return "Microphone access is blocked. Click the icon at the left of the address bar, allow the microphone, then press Try again.";
    case "NotFoundError":
      return "No microphone was found. Connect one, then press Try again.";
    case "NotReadableError":
      return "The microphone is in use by another app. Close that app, then press Try again.";
    default:
      return "Oduo couldn't open the microphone. Press Try again.";
  }
}

function request() {
  retry.hidden = true;
  close.hidden = true;
  navigator.mediaDevices.getUserMedia({ audio: true })
    .then((s) => {
      s.getTracks().forEach((t) => t.stop());
      msg.textContent = "Done. Microphone access is allowed. You can close this tab and start transcribing.";
      close.hidden = false;
      close.focus();
    })
    .catch((e) => {
      msg.textContent = explain(e);
      retry.hidden = false;
      retry.focus();
    });
}

retry.addEventListener("click", request);
close.addEventListener("click", () => window.close());
request();
