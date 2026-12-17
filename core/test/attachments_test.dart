import 'package:forgeai_core/forgeai_core.dart';
import 'package:test/test.dart';

void main() {
  group('附件说明（两端共用同一份文案）', () {
    test('没有附件时不追加任何内容', () {
      expect(attachmentNote(const <String>[]), isEmpty);
      expect(requirementWithAttachments('看图', const <String>[]), '看图');
    });

    test('有附件时给出路径清单与 img.view 提示', () {
      final String note =
          attachmentNote(<String>['.forgeai/uploads/a.png', 'b.jpg']);
      expect(note, contains('img.view'));
      expect(note, contains('- .forgeai/uploads/a.png'));
      expect(note, contains('- b.jpg'));

      final String req = requirementWithAttachments('这张图写了啥', <String>['a.png']);
      expect(req.startsWith('这张图写了啥\n\n'), isTrue);
      expect(req, contains('- a.png'));
    });

    test('只有图片没有文字时，说明本身就是完整需求', () {
      final String req = requirementWithAttachments('   ', <String>['a.png']);
      expect(req.startsWith('[用户附了 1 张图片'), isTrue);
    });
  });
}
