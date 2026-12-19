# Hướng Dẫn Tạo File Cài Đặt EXE

## Bước 1: Cài Đặt Inno Setup

1. **Tải Inno Setup Compiler:**
   - Truy cập: https://jrsoftware.org/isdl.php
   - Tải phiên bản mới nhất (Inno Setup 6.x)
   - Chạy file cài đặt và làm theo hướng dẫn

2. **Kiểm tra cài đặt:**
   - Mở Command Prompt và chạy:
   ```powershell
   "C:\Program Files (x86)\Inno Setup 6\ISCC.exe" /?
   ```
   - Nếu hiển thị help message, cài đặt thành công!

## Bước 2: Build Ứng Dụng Flutter

Trước khi tạo installer, cần build ứng dụng Flutter:

```powershell
flutter build windows --release
```

Lệnh này sẽ tạo file exe tại: `build\windows\x64\runner\Release\note_app.exe`

## Bước 3: Tạo File Cài Đặt EXE

### Cách 1: Sử dụng Script PowerShell (Khuyến nghị)

Chạy script tự động:

```powershell
.\installers\build-installer.ps1
```

### Cách 2: Chạy Thủ Công

```powershell
"C:\Program Files (x86)\Inno Setup 6\ISCC.exe" .\installers\installer_script.iss
```

## Kết Quả

Sau khi chạy xong, file cài đặt sẽ được tạo tại:
- `installers\SafeNoteSetup.exe`

## Các Tùy Chỉnh

Để thay đổi thông tin installer, chỉnh sửa file `installer_script.iss`:

- **Tên ứng dụng**: Dòng 4 - `MyAppName`
- **Phiên bản**: Dòng 5 - `MyAppVersion`
- **Tên tác giả**: Dòng 6 - `MyAppPublisher`
- **Website**: Dòng 7 - `MyAppURL`
- **Tên file output**: Dòng 26 - `OutputBaseFilename`

## Lưu Ý

- Đảm bảo đã build ứng dụng Release trước khi tạo installer
- File exe phải tồn tại tại `build\windows\x64\runner\Release\`
- Nếu gặp lỗi, kiểm tra đường dẫn Inno Setup trong script PowerShell
