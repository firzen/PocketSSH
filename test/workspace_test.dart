import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketssh/main.dart';

void main() {
  testWidgets('empty workspace does not claim an established connection', (tester) async {
    await tester.pumpWidget(const PocketSSH());
    expect(find.textContaining('还没有主机'), findsOneWidget);
    expect(find.text('已连接'), findsNothing);
    await tester.tap(find.byTooltip('同步'));
    await tester.pump();
    expect(find.text('WebDAV 同步尚未实现'), findsOneWidget);
  });

  testWidgets('quick connection validates host input', (tester) async {
    await tester.pumpWidget(const PocketSSH());
    await tester.tap(find.byTooltip('快速连接').first);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '打开会话'));
    await tester.pump();
    expect(find.text('请输入主机地址'), findsOneWidget);
    expect(find.text('请输入用户名'), findsOneWidget);
  });
}
