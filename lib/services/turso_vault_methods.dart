
  // ============== VAULT ITEMS METHODS ==============
  
  /// Sync vault item to server (already encrypted)
  Future<void> saveVaultItem(Map<String, dynamic> item) async {
    await _executeQuery(
      '''INSERT OR REPLACE INTO vault_items 
         (id, title, username, password, notes, created_at, updated_at)
         VALUES (?, ?, ?, ?, ?, ?, ?)''',
      [
        item['id'],
        item['title'],
        item['username'],
        item['password'],
        item['notes'],
        item['created_at'],
        item['updated_at'],
      ],
    );
  }

  /// Get all vault items from server
  Future<List<Map<String, dynamic>>> getAllVaultItems() async {
    final response = await _executeQuery(
      'SELECT id, title, username, password, notes, created_at, updated_at FROM vault_items ORDER BY created_at DESC',
    );

    if (response != null && response['results'] != null) {
      final results = response['results'] as List;
      if (results.isNotEmpty) {
        final result = results[0];
        
        if (result['response'] != null && result['response']['result'] != null) {
          final resultData = result['response']['result'];
          final rows = resultData['rows'] as List? ?? [];
          final cols = resultData['cols'] as List? ?? [];
          
          return rows.map((row) {
            final Map<String, dynamic> itemMap = {};
            final rowData = row as List;
            for (int i = 0; i < cols.length; i++) {
              final colName = cols[i]['name'] as String;
              final cellValue = rowData[i];
              if (cellValue is Map) {
                itemMap[colName] = cellValue['value'];
              } else {
                itemMap[colName] = cellValue;
              }
            }
            return itemMap;
          }).toList();
        }
      }
    }
    return [];
  }

  /// Delete vault item from server
  Future<void> deleteVaultItem(String id) async {
    await _executeQuery(
      'DELETE FROM vault_items WHERE id = ?',
      [id],
    );
  }

  /// Update vault item on server
  Future<void> updateVaultItem(Map<String, dynamic> item) async {
    await _executeQuery(
      '''UPDATE vault_items 
         SET title = ?, username = ?, password = ?, notes = ?, updated_at = ?
         WHERE id = ?''',
      [
        item['title'],
        item['username'],
        item['password'],
        item['notes'],
        item['updated_at'],
        item['id'],
      ],
    );
  }
