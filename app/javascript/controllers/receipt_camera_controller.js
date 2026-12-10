import { Controller } from "@hotwired/stimulus";

const pendingCameraKey = "sure-receipt-camera-pending";
const preferredCameraKey = "sure-receipt-preferred-camera";

export default class extends Controller {
  static targets = [
    "cameraFile",
    "existingFile",
    "video",
    "panel",
    "status",
    "preview",
    "cameraChoice",
    "cameraSelect",
  ];

  static values = {
    opening: String,
    photoReady: String,
    fileReady: String,
    unavailable: String,
    notReady: String,
    noPhotoReturned: String,
    currentCamera: String,
    cameraNumber: String,
    uploading: String,
  };

  connect() {
    const openedAt = Number(sessionStorage.getItem(pendingCameraKey));
    if (openedAt && Date.now() - openedAt < 5 * 60 * 1000) {
      sessionStorage.removeItem(pendingCameraKey);
      if (this.cameraFileTarget.files.length === 0)
        this.showCameraReturnStatus();
    } else if (openedAt) {
      sessionStorage.removeItem(pendingCameraKey);
    }
  }

  nativePickerOpened() {
    this.nativePickerPending = true;
    sessionStorage.setItem(pendingCameraKey, String(Date.now()));
  }

  checkCameraReturn() {
    if (!this.nativePickerPending || document.visibilityState !== "visible")
      return;

    clearTimeout(this.cameraReturnTimer);
    this.cameraReturnTimer = setTimeout(() => {
      if (!this.nativePickerPending) return;
      this.nativePickerPending = false;
      sessionStorage.removeItem(pendingCameraKey);
      this.showCameraReturnStatus();
    }, 1000);
  }

  async start() {
    await this.openCamera();
  }

  async changeCamera() {
    const deviceId = this.cameraSelectTarget.value;
    if (await this.openCamera(deviceId, false)) {
      try {
        localStorage.setItem(preferredCameraKey, deviceId);
      } catch {
        // Camera selection still works when browser storage is unavailable.
      }
    }
  }

  async openCamera(deviceId, selectPreferred = true) {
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
          ...(deviceId
            ? { deviceId: { exact: deviceId } }
            : { facingMode: { ideal: "environment" } }),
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
      await this.showCameraChoices(stream, selectPreferred);
      return true;
    } catch {
      this.stopStream();
      this.statusTarget.textContent = this.unavailableValue;
      return false;
    }
  }

  async showCameraChoices(stream, selectPreferred) {
    if (!navigator.mediaDevices.enumerateDevices) return;

    try {
      const devices = (await navigator.mediaDevices.enumerateDevices()).filter(
        (device) => device.kind === "videoinput" && device.deviceId,
      );
      if (this.stream !== stream || devices.length < 2) return;

      const currentId = stream.getVideoTracks()[0]?.getSettings().deviceId;
      const options = devices.map(
        (device, index) =>
          new Option(
            device.label || `${this.cameraNumberValue} ${index + 1}`,
            device.deviceId,
            false,
            device.deviceId === currentId,
          ),
      );
      if (!devices.some((device) => device.deviceId === currentId)) {
        options.unshift(new Option(this.currentCameraValue, "", true, true));
      }
      this.cameraSelectTarget.replaceChildren(...options);
      this.cameraChoiceTarget.hidden = false;

      if (selectPreferred) {
        const preferredId = this.preferredCameraId(devices);
        if (preferredId && preferredId !== currentId) {
          if (!(await this.openCamera(preferredId, false))) {
            await this.openCamera(undefined, false);
          }
        }
      }
    } catch {
      this.cameraChoiceTarget.hidden = true;
    }
  }

  preferredCameraId(devices) {
    try {
      const savedId = localStorage.getItem(preferredCameraKey);
      if (devices.some((device) => device.deviceId === savedId)) return savedId;
    } catch {
      // Fall back to a camera label when browser storage is unavailable.
    }

    const mainCamera = devices.find(
      (device) =>
        /main|primary|standard/i.test(device.label) &&
        !/front|selfie|user|ultra[ -]?wide|telephoto|macro|depth/i.test(
          device.label,
        ),
    );
    const rearCameras = devices.filter(
      (device) =>
        /back|rear|environment/i.test(device.label) &&
        !/ultra[ -]?wide|telephoto|macro|depth/i.test(device.label),
    );
    return (
      mainCamera?.deviceId || rearCameras[0]?.deviceId
    );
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
      this.showPreview(canvas);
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
    this.nativePickerPending = false;
    clearTimeout(this.cameraReturnTimer);
    sessionStorage.removeItem(pendingCameraKey);
    this.clearPreview();
    if (this.cameraFileTarget.files.length > 0)
      this.existingFileTarget.value = "";
    if (this.cameraFileTarget.files.length > 0) this.showSelection();
    else this.showCameraReturnStatus();
  }

  existingSelected() {
    this.clearPreview();
    if (this.existingFileTarget.files.length > 0)
      this.cameraFileTarget.value = "";
    this.showSelection();
  }

  showUploadStatus() {
    if (
      this.cameraFileTarget.files.length ||
      this.existingFileTarget.files.length
    )
      this.statusTarget.textContent = this.uploadingValue;
  }

  disconnect() {
    clearTimeout(this.cameraReturnTimer);
    this.stopStream();
    this.clearPreview();
  }

  showPreview(source) {
    try {
      const thumbnail = document.createElement("canvas");
      const scale = Math.min(1, 480 / Math.max(source.width, source.height));
      thumbnail.width = Math.max(1, Math.round(source.width * scale));
      thumbnail.height = Math.max(1, Math.round(source.height * scale));
      thumbnail
        .getContext("2d")
        .drawImage(source, 0, 0, thumbnail.width, thumbnail.height);
      this.previewTarget.src = thumbnail.toDataURL("image/jpeg", 0.7);
      this.previewTarget.hidden = false;
      thumbnail.width = 0;
      thumbnail.height = 0;
    } catch {
      this.clearPreview();
    }
  }

  clearPreview() {
    this.previewTarget.hidden = true;
    this.previewTarget.removeAttribute("src");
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

  showCameraReturnStatus() {
    if (this.existingFileTarget.files.length > 0) this.showSelection();
    else this.statusTarget.textContent = this.noPhotoReturnedValue;
  }

  stopStream() {
    this.stream?.getTracks().forEach((track) => track.stop());
    this.stream = null;
    this.videoTarget.srcObject = null;
    this.panelTarget.hidden = true;
    this.cameraChoiceTarget.hidden = true;
  }
}
