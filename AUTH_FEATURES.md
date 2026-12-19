# Tính Năng Đăng Nhập & Quản Lý Tài Khoản

## ✅ Tính Năng Đã Triển Khai

### 1. Tích Hợp Google Login
- ✅ Đăng nhập bằng tài khoản Google
- ✅ Tự động lấy thông tin email, tên từ Google
- ✅ UI đẹp với nút "Đăng nhập với Google"

### 2. Chuyển đổi Dữ liệu Orphan
- ✅ Tự động phát hiện dữ liệu không có `user_id` (orphan data)
- ✅ Khi đăng nhập/đăng ký, tự động chuyển toàn bộ dữ liệu orphan vào tài khoản
- ✅ Áp dụng cho: Notes, Chat Sessions, Chat History, AI Settings

### 3. Chặn Đồng Bộ Khi Chưa Đăng Nhập
- ✅ Kiểm tra `isLoggedIn` trong `SyncService.syncAll()`
- ✅ Hiển thị thông báo "Vui lòng đăng nhập để đồng bộ dữ liệu"
- ✅ Ngăn chặn việc đồng bộ dữ liệu khi chưa xác định được user quản lý

### 4. Chuyển đổi Login/Register
- ✅ Nút "Chưa có tài khoản? Đăng ký ngay"
- ✅ Nút "Đã có tài khoản? Đăng nhập"
- ✅ Animation mượt mà khi chuyển đổi
- ✅ Cùng một màn hình, không cần navigate

### 5. Đăng Xuất Với Xóa Dữ Liệu
- ✅ Dialog xác nhận với 3 lựa chọn:
  - Hủy
  - Chỉ đăng xuất
  - Xóa dữ liệu (XÓA TOÀN BỘ)
- ✅ Khi chọn "Xóa dữ liệu", xóa ngay lập tức:
  - Tất cả notes của user
  - Tất cả chat sessions
  - Tất cả chat history
  - Tất cả AI settings
- ✅ Sign out khỏi Google nếu đã đăng nhập bằng Google

### 6. Không Bắt Buộc Đăng Nhập
- ✅ Người dùng có thể sử dụng app mà không cần đăng nhập
- ✅ Dữ liệu được lưu local với `user_id = null`
- ✅ Khi đăng nhập lần đầu, dữ liệu sẽ được chuyển vào tài khoản

## 🎨 UI/UX

### Login Screen
- Gradient background đẹp mắt (dark/light mode)
- Icon app lớn ở đầu
- Card form đăng nhập bo tròn, có shadow
- Loading indicator khi đang xử lý
- Error message màu đỏ rõ ràng
- Nút chuyển đổi Login/Register dễ thấy
- Divider "hoặc" giữa form và Google button

### Settings Screen
- Account Card hiển thị trạng thái đăng nhập
- Nút "Đăng nhập" nổi bật khi chưa đăng nhập
- Avatar với chữ cái đầu khi đã đăng nhập
- Nút Logout màu đỏ với icon rõ ràng

## 📝 Cách Sử Dụng

### Kịch Bản 1: User Mới
1. Mở app lần đầu → Vào thẳng app (không cần đăng nhập)
2. Tạo vài ghi chú, chat với AI
3. Muốn đồng bộ → Vào Settings → Nhấn "Đăng nhập"
4. Chọn "Đăng ký ngay" → Nhập username, password
5. Đăng ký thành công → Tất cả dữ liệu vừa tạo đã được chuyển vào tài khoản
6. Có thể đồng bộ lên server

### Kịch Bản 2: User Quay Lại
1. Mở app → Vào thẳng app
2. Vào Settings → Nhấn "Đăng nhập"
3. Chọn "Đăng nhập" hoặc "Đăng nhập với Google"
4. Đăng nhập thành công → Dữ liệu được đồng bộ từ server

### Kịch Bản 3: Đăng Xuất
1. Vào Settings → Nhấn nút Logout (màu đỏ)
2. Dialog xuất hiện với 3 lựa chọn
3. Chọn "Chỉ đăng xuất" → Dữ liệu vẫn còn trên máy
4. Chọn "Xóa dữ liệu" → ⚠️ Tất cả dữ liệu bị xóa ngay lập tức

## 🔧 Technical Details

### Files Modified/Created
- ✅ `lib/services/auth_service.dart` - Thêm Google Sign-In, migrate data, logout options
- ✅ `lib/services/sync_service.dart` - Thêm check login trước khi sync
- ✅ `lib/screens/login_screen.dart` - NEW - Màn hình login/register
- ✅ `lib/screens/settings_screen.dart` - Cập nhật logout, navigate to login
- ✅ `lib/main.dart` - Không bắt buộc login, luôn vào MainNavigationScreen
- ✅ `pubspec.yaml` - Thêm `google_sign_in: ^6.2.1`

### Database Schema
Các bảng đã có cột `user_id TEXT`:
- `notes`
- `chat_sessions`
- `chat_history`
- `ai_settings` (composite primary key: key, user_id)

### Flow Migrate Orphan Data
```dart
_migrateOrphanData(userId) {
  UPDATE notes SET user_id = ? WHERE user_id IS NULL
  UPDATE chat_sessions SET user_id = ? WHERE user_id IS NULL
  UPDATE chat_history SET user_id = ? WHERE user_id IS NULL
  UPDATE ai_settings SET user_id = ? WHERE user_id IS NULL
}
```

## 🚀 Next Steps (Optional)

### Google Sign-In Configuration
1. Tạo OAuth Client ID trong Google Cloud Console
2. Cấu hình cho Android (SHA-1 fingerprint)
3. Cấu hình cho iOS (URL Scheme)
4. Chi tiết xem file `GOOGLE_SIGNIN_SETUP.md`

### Server-Side Validation (Phase 2)
- Verify username/password với Turso
- Store hashed passwords
- Validate uniqueness
- JWT tokens

## 📚 References
- Google Sign-In Package: https://pub.dev/packages/google_sign_in
- SQLite Multi-user: https://www.sqlite.org/lang_createtable.html
- Flutter Auth Best Practices: https://flutter.dev/docs/cookbook
