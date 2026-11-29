import { Controller } from "@hotwired/stimulus";

export default class extends Controller {
  static targets = ["cameraFile", "existingFile", "video", "panel", "status"];

  static values = {
    opening: String,
    photoReady: String,
    fileReady: String,
    unavailable: String,
    notReady: String,
  };

  async start() {
    if (!navigator.mediaDevices?.getUserMedia) {
      this.statusTarget.textContent = this.unavailableValue;
      return;
    }

    this.stopStream();
    this.statusTarget.textContent = this.openingValue;

    try {
      this.stream = await navigator.mediaDevices.getUserMedia({
        audio: false,
        video: {
          facingMode: { ideal: "environment" },
          width: { ideal: 1920 },
          height: { ideal: 2560 },
        },
      });
      const stream = this.stream;
      this.videoTarget.srcObject = stream;
      await this.videoTarget.play();
      if (this.stream !== stream) return;
      this.panelTarget.hidden = false;
      this.statusTarget.textContent = "";
    } catch {
      this.stopStream();
      this.statusTarget.textContent = this.unavailableValue;
    }
  }

  async capture() {
    const video = this.videoTarget;
    if (!video.videoWidth || !video.videoHeight) {
      this.statusTarget.textContent = this.notReadyValue;
      return;
    }

    const scale = Math.min(
      1,
      2400 / Math.max(video.videoWidth, video.videoHeight),
    );
    const canvas = document.createElement("canvas");
    canvas.width = Math.round(video.videoWidth * scale);
    canvas.height = Math.round(video.videoHeight * scale);

    try {
      canvas
        .getContext("2d")
        .drawImage(video, 0, 0, canvas.width, canvas.height);
      const blob = await new Promise((resolve) =>
        canvas.toBlob(resolve, "image/jpeg", 0.82),
      );
      if (!blob) throw new Error("Camera capture failed");

      const file = new File([blob], `receipt-${Date.now()}.jpg`, {
        type: "image/jpeg",
      });
      const transfer = new DataTransfer();
      transfer.items.add(file);
      this.cameraFileTarget.files = transfer.files;
      this.existingFileTarget.value = "";
      this.nativeSelected();
      this.stopStream();
    } catch {
      this.stopStream();
      this.statusTarget.textContent = this.unavailableValue;
    } finally {
      canvas.width = 0;
      canvas.height = 0;
    }
  }

  cancel() {
    this.stopStream();
    this.showSelection();
  }

  nativeSelected() {
    if (this.cameraFileTarget.files.length > 0)
      this.existingFileTarget.value = "";
    this.showSelection();
  }

  existingSelected() {
    if (this.existingFileTarget.files.length > 0)
      this.cameraFileTarget.value = "";
    this.showSelection();
  }

  disconnect() {
    this.stopStream();
  }

  showSelection() {
    const photo = this.cameraFileTarget.files[0];
    const existing = this.existingFileTarget.files[0];
    if (photo) {
      this.statusTarget.textContent = `${this.photoReadyValue} (${photo.name})`;
    } else if (existing) {
      this.statusTarget.textContent = `${this.fileReadyValue} (${existing.name})`;
    } else {
      this.statusTarget.textContent = "";
    }
  }

  stopStream() {
    this.stream?.getTracks().forEach((track) => track.stop());
    this.stream = null;
    this.videoTarget.srcObject = null;
    this.panelTarget.hidden = true;
  }
}
