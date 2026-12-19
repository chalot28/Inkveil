class NoteTemplate {
  final String id;
  final String name;
  final String icon;
  final String defaultTitle;
  final List<String> tags;
  final String content;

  const NoteTemplate({
    required this.id,
    required this.name,
    required this.icon,
    required this.defaultTitle,
    required this.tags,
    required this.content,
  });

  static const List<NoteTemplate> presets = [
    NoteTemplate(
      id: 'build_pc',
      name: 'Cấu hình Build PC',
      icon: '🖥️',
      defaultTitle: 'Cấu hình Build PC mới',
      tags: ['pc', 'phần-cứng'],
      content:
          '# Dự toán cấu hình PC\n\n- CPU: \n- Mainboard: \n- RAM: \n- SSD: \n- GPU: \n- Nguồn (PSU): \n\nTổng dự toán: 0k + 0k =\n',
    ),
    NoteTemplate(
      id: 'ai_prompt',
      name: 'Lưu Prompt AI',
      icon: '✦',
      defaultTitle: 'Prompt: ',
      tags: ['prompt', 'ai'],
      content:
          '# Role & Context\nBạn là chuyên gia...\n\n# Nhiệm vụ\n1. \n2. \n\n# Ràng buộc đầu ra\n- Ngắn gọn, chính xác.\n',
    ),
    NoteTemplate(
      id: 'daily_journal',
      name: 'Nhật ký & Mục tiêu',
      icon: '📓',
      defaultTitle: 'Nhật ký hôm nay',
      tags: ['nhật-ký', 'kế-hoạch'],
      content:
          '# Việc cần làm hôm nay\n[ ] Việc ưu tiên 1\n[ ] Việc ưu tiên 2\n\n# Ghi chú nhanh\n- \n',
    ),
    NoteTemplate(
      id: 'presentation',
      name: 'Kịch bản thuyết trình',
      icon: '🎤',
      defaultTitle: 'Kịch bản: ',
      tags: ['kịch-bản', 'công-việc'],
      content:
          '# Mở đầu (Hook)\n- \n\n# Nội dung chính\n1. Vấn đề:\n2. Giải pháp:\n\n# Kết luận & Call to Action\n- \n',
    ),
  ];
}
