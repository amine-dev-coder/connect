---
description: How to install and run the app on a physical Android phone
---

To install the "Connect" app on your Android phone, follow these steps:

### 1. Enable Developer Options on your Phone
1. Open **Settings** on your phone.
2. Go to **About Phone** (usually at the bottom).
3. Tap **Build Number** 7 times until it says "You are now a developer!".
4. Go back to Settings > **System** (or Additional Settings) > **Developer Options**.
5. Enable **USB Debugging**.

### 2. Connect your Phone to your PC
1. Connect your phone using a high-quality USB cable.
2. If prompted on your phone, select **"Allow USB Debugging"** (check "Always allow from this computer").
3. Set the USB mode to **"File Transfer"** if requested.

### 3. Verify Connection
Run this command in your terminal to ensure your phone is recognized:
```powershell
flutter devices
```

### 4. Install the App (Two Options)

#### Option A: Run directly (Best for testing)
This installs the app and lets you see logs/errors in real-time.
```powershell
flutter run
```

#### Option B: Build an APK (Best for sharing)
This creates a standalone file you can send to other phones.
1. Run the build command:
```powershell
flutter build apk --release
```
2. The file will be located at:
   `build\app\outputs\flutter-apk\app-release.apk`
3. Copy this `.apk` file to your phone and open it to install.

> [!NOTE]
> If you have an iPhone, you must use a Mac with Xcode installed to build or run the app on your device.
