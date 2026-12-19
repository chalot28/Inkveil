# Tính năng Sync Offline-First

## Cách hoạt động

### 1. **Offline-First Architecture**
- Dữ liệu luôn được lưu vào SQLite local trước
- Sau đó mới đồng bộ lên Turso server (nếu có mạng)
- App hoạt động bình thường ngay cả khi offline

### 2. **Auto-Sync khi mở app**
- Mỗi lần mở app, tự động đồng bộ với server
- Quá trình đồng bộ chạy ngầm, không chặn UI
- Hiển thị spinner khi đang sync

### 3. **Conflict Resolution (Giải quyết xung đột)**
Khi cùng 1 ghi chú được sửa cả ở local và server:
- So sánh `updated_at` (thời gian cập nhật)
- **Giữ bản mới nhất** (dựa vào timestamp)
- Bỏ bản cũ hơn

**Ví dụ:**
```
Local:  ID=1, updated_at="2026-01-21 15:00:00"
Server: ID=1, updated_at="2026-01-21 14:00:00"
→ Kết quả: Giữ bản local (mới hơn), sync lên server
```

### 4. **Quy trình Tạo/Sửa ghi chú**

**Khi TẠO mới:**
1. Lưu vào SQLite local ngay lập tức
2. Kiểm tra kết nối mạng
3. Nếu có mạng → Upload lên Turso server
4. Nếu không có mạng → Đánh dấu "chưa sync", sẽ sync sau

**Khi SỬA:**
1. Cập nhật SQLite local với `updated_at` = now
2. Kiểm tra kết nối mạng  
3. Nếu có mạng → Cập nhật lên server
4. Nếu không có mạng → Đánh dấu "chưa sync"

### 5. **Quy trình Đồng bộ (Sync)**

```
1. Kiểm tra kết nối mạng
   ↓
2. Lấy dữ liệu từ Server và Local
   ↓
3. Merge dữ liệu:
   - Note chỉ có ở Server → Tải về local
   - Note chỉ có ở Local → Giữ lại (sẽ upload sau)
   - Note có cả 2 bên → So sánh updated_at, giữ bản mới
   ↓
4. Cập nhật Local Database
   ↓
5. Upload các note local mới hơn lên Server
```

## Các Scenario

### Scenario 1: Tạo note khi Offline
```
1. User tạo note "ABC"
2. Lưu vào local SQLite ✓
3. Không có mạng → Hiện "Đã lưu offline"
4. Khi có mạng lại → Auto sync lên server
```

### Scenario 2: Sửa note khi có mạng
```
1. User sửa note "ABC" → "XYZ"
2. Lưu vào local ✓
3. Có mạng → Sync lên server ✓
4. Hiện "Đã cập nhật và đồng bộ"
```

### Scenario 3: Conflict - Cả 2 bên đều sửa
```
Trường hợp: User sửa offline, người khác sửa trên server

Local:  Note ID=1, content="Version A", updated_at="15:30"
Server: Note ID=1, content="Version B", updated_at="15:00"

→ Khi sync:
  - So sánh: 15:30 > 15:00
  - Giữ "Version A" (local mới hơn)
  - Upload "Version A" lên server
  - "Version B" bị ghi đè
```

### Scenario 4: Mở app sau khi offline lâu
```
1. Mở app
2. Load local data → Hiện ngay danh sách (nhanh)
3. Background sync với server
4. Nếu có note mới trên server → Tải về và hiện
5. Nếu có conflict → Resolve tự động
```

## Technical Details

### Database Schema

**Local SQLite:**
```sql
CREATE TABLE notes (
  id INTEGER PRIMARY KEY,
  title TEXT NOT NULL,
  content TEXT,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL,
  is_synced INTEGER DEFAULT 0  -- 0 = chưa sync, 1 = đã sync
)
```

**Turso (Server):**
```sql
CREATE TABLE notes (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  title TEXT NOT NULL,
  content TEXT,
  created_at TEXT DEFAULT CURRENT_TIMESTAMP,
  updated_at TEXT DEFAULT CURRENT_TIMESTAMP
)
```

### Services

1. **LocalDatabaseService** - Quản lý SQLite local
2. **TursoService** - Giao tiếp với Turso API
3. **SyncService** - Logic đồng bộ và conflict resolution

## Lưu ý

- ⚠️ Conflict resolution hiện tại: **Last Write Wins** (bản mới nhất thắng)
- 📱 Hoạt động tốt nhất khi 1 user 1 device
- 🔄 Auto-sync khi: mở app, refresh, sau khi tạo/sửa note
- 💾 Dữ liệu luôn an toàn ở local, không bao giờ mất
