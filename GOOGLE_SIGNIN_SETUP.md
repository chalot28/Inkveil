# Hướng Dẫn Cấu Hình Google Sign-In

## Tổng Quan
App hiện đã tích hợp đầy đủ các tính năng:
- ✅ Đăng nhập bằng username/password
- ✅ Đăng ký tài khoản mới
- ✅ Đăng nhập bằng Google
- ✅ Chuyển đổi dữ liệu orphan (không có user_id) vào tài khoản đăng nhập
- ✅ Chặn đồng bộ nếu chưa đăng nhập
- ✅ Đăng xuất với tùy chọn xóa dữ liệu local

## Sử Dụng App
1. **Không bắt buộc đăng nhập**: Người dùng có thể sử dụng app mà không cần đăng nhập ngay
2. **Đăng nhập khi cần**: Truy cập Settings → Tài Khoản → Nhấn "Đăng nhập"
3. **Chuyển đổi Login/Register**: Trong màn hình đăng nhập, có nút chuyển đổi giữa Đăng nhập và Đăng ký
4. **Đồng bộ**: Chỉ cho phép đồng bộ khi đã đăng nhập
5. **Đăng xuất**: Có tùy chọn "Chỉ đăng xuất" hoặc "Xóa dữ liệu"

## Cấu Hình Google Sign-In (Tùy chọn)

### Android
1. Tạo OAuth Client ID trong Google Cloud Console:
   - Truy cập https://console.cloud.google.com/
   - Chọn hoặc tạo project
   - Vào "APIs & Services" → "Credentials"
   - Tạo "OAuth 2.0 Client ID" cho Android
   - Nhập SHA-1 fingerprint (lấy bằng `gradlew signingReport`)

2. Cập nhật `android/app/google-services.json` (nếu dùng Firebase)

3. Không cần cấu hình thêm gì trong code, package đã tự động xử lý

### iOS
1. Tạo OAuth Client ID cho iOS trong Google Cloud Console
2. Thêm URL Scheme vào `ios/Runner/Info.plist`:
   ```xml
   <key>CFBundleURLTypes</key>
   <array>
     <dict>
       <key>CFBundleURLSchemes</key>
       <array>
         <string>com.googleusercontent.apps.YOUR_CLIENT_ID</string>
       </array>
     </dict>
   </array>
   ```

### Web
1. Thêm vào `web/index.html` trong `<head>`:
   ```html
   <meta name="google-signin-client_id" content="YOUR_WEB_CLIENT_ID.apps.googleusercontent.com">
   ```

## Lưu Ý
- Nếu không cấu hình Google Sign-In, nút "Đăng nhập với Google" vẫn hiển thị nhưng sẽ báo lỗi khi nhấn
- Người dùng vẫn có thể đăng nhập bằng username/password
- Tất cả dữ liệu đã tồn tại sẽ được chuyển vào tài khoản khi đăng nhập lần đầu

## Kiểm Tra
1. Chạy app
2. Sử dụng app mà không đăng nhập (tạo vài ghi chú test)
3. Vào Settings → Đăng nhập → Tạo tài khoản mới
4. Kiểm tra xem các ghi chú test vẫn còn (đã được migrate vào tài khoản)
5. Thử đồng bộ
6. Đăng xuất và chọn "Xóa dữ liệu" để test tính năng xóa
