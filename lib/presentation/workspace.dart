import 'package:flutter/material.dart';
import '../sessions/session.dart';

class Workspace extends StatefulWidget {
  const Workspace({super.key});
  @override
  State<Workspace> createState() => _WorkspaceState();
}

class _WorkspaceState extends State<Workspace> {
  final List<Host> hosts = [];
  final List<Host> tabs = [];
  final Map<Host, TextEditingController> drafts = {};
  Host? selected;
  String query = '';
  bool mobileTerminal = false;

  @override
  void dispose() {
    for (final controller in drafts.values) { controller.dispose(); }
    super.dispose();
  }

  void notice(String message) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));

  void open(Host host) {
    setState(() {
      if (!tabs.contains(host)) tabs.add(host);
      drafts.putIfAbsent(host, TextEditingController.new);
      selected = host;
      mobileTerminal = true;
    });
  }

  void close(Host host) {
    setState(() {
      tabs.remove(host);
      drafts.remove(host)?.dispose();
      if (selected == host) selected = tabs.isEmpty ? null : tabs.last;
      if (tabs.isEmpty) mobileTerminal = false;
    });
  }

  Future<void> quickConnect() async {
    final form = GlobalKey<FormState>();
    final address = TextEditingController();
    final user = TextEditingController();
    final port = TextEditingController(text: '22');
    bool save = false;
    final host = await showDialog<Host>(context: context, builder: (context) => StatefulBuilder(builder: (context, update) => AlertDialog(
      title: const Text('快速连接'),
      content: SizedBox(width: 380, child: Form(key: form, child: Column(mainAxisSize: MainAxisSize.min, children: [
        const Text('SSH 尚未接入。当前仅创建本次工作空间的会话配置。'),
        const SizedBox(height: 16),
        TextFormField(controller: address, decoration: const InputDecoration(labelText: '主机地址'), validator: (v) => v == null || v.trim().isEmpty ? '请输入主机地址' : null),
        const SizedBox(height: 12),
        TextFormField(controller: user, decoration: const InputDecoration(labelText: '用户名'), validator: (v) => v == null || v.trim().isEmpty ? '请输入用户名' : null),
        const SizedBox(height: 12),
        TextFormField(controller: port, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: '端口'), validator: (v) { final n = int.tryParse(v ?? ''); return n == null || n < 1 || n > 65535 ? '端口范围为 1–65535' : null; }),
        CheckboxListTile(contentPadding: EdgeInsets.zero, title: const Text('加入主机列表（仅本次运行）'), value: save, onChanged: (v) => update(() => save = v ?? false)),
      ]))),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')), FilledButton(onPressed: () {
        if (form.currentState!.validate()) Navigator.pop(context, Host(name: address.text.trim(), address: address.text.trim(), user: user.text.trim(), port: int.parse(port.text)));
      }, child: const Text('打开会话'))],
    )));
    if (host != null && mounted) {
      if (save) hosts.add(host);
      open(host);
    }
    // Dialog exit animations may still refer to these controllers.
    await Future<void>.delayed(const Duration(milliseconds: 300));
    address.dispose(); user.dispose(); port.dispose();
  }

  Widget hostList(bool mobile) {
    final filtered = hosts.where((h) => '${h.name} ${h.address} ${h.user}'.toLowerCase().contains(query.toLowerCase())).toList();
    return ColoredBox(color: const Color(0xff191c23), child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const ListTile(leading: Icon(Icons.terminal, color: Color(0xffa7adff)), title: Text('PocketSSH'), subtitle: Text('个人工作空间')),
      Padding(padding: const EdgeInsets.all(12), child: TextField(decoration: const InputDecoration(hintText: '搜索主机…', prefixIcon: Icon(Icons.search)), onChanged: (v) => setState(() => query = v))),
      const Padding(padding: EdgeInsets.all(16), child: Text('HOSTS / 主机', style: TextStyle(color: Colors.white54, fontSize: 11))),
      Expanded(child: filtered.isEmpty ? Center(child: Padding(padding: const EdgeInsets.all(20), child: Text(hosts.isEmpty ? '还没有主机\n通过快速连接开始' : '没有匹配的主机', textAlign: TextAlign.center))) : ListView(children: [
        for (final group in filtered.map((h) => h.group).toSet()) ...[
          Padding(padding: const EdgeInsets.all(12), child: Text(group, style: const TextStyle(color: Colors.white54))),
          for (final host in filtered.where((h) => h.group == group)) GestureDetector(
            onDoubleTap: () => open(host),
            child: ListTile(selected: selected == host, leading: const Icon(Icons.computer), title: Text(host.name, overflow: TextOverflow.ellipsis), subtitle: Text('${host.user} · 未连接'), onTap: () { if (mobile) { open(host); } else { setState(() => selected = host); } }, trailing: IconButton(tooltip: '打开会话', icon: const Icon(Icons.chevron_right), onPressed: () => open(host))),
          ),
        ],
      ])),
    ]));
  }

  Widget terminal(bool mobile) {
    final host = selected;
    final controller = drafts[host];
    return Column(children: [
      SizedBox(height: 52, child: ListView(scrollDirection: Axis.horizontal, children: [for (final tab in tabs) Padding(padding: const EdgeInsets.only(left: 6), child: InputChip(selected: selected == tab, label: Text(tab.name), onPressed: () => setState(() => selected = tab), onDeleted: () => close(tab)))])),
      Expanded(child: Container(width: double.infinity, color: const Color(0xff12151c), padding: const EdgeInsets.all(24), child: host == null || controller == null
        ? const Center(child: Text('PocketSSH\n打开会话以开始\nSSH 技术验证尚未完成', textAlign: TextAlign.center, style: TextStyle(color: Colors.white54, height: 2)))
        : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('${host.user}@${host.address}:${host.port}', style: const TextStyle(color: Color(0xffa7adff), fontFamily: 'monospace')),
          const SizedBox(height: 16),
          const Text('未连接 · SSH 传输尚未实现', style: TextStyle(color: Colors.white60)),
          const SizedBox(height: 12),
          const Text('命令草稿保留在当前标签内；接入真实终端前不会执行。'),
          const SizedBox(height: 24),
          TextField(controller: controller, maxLines: null, decoration: const InputDecoration(labelText: '命令草稿'), style: const TextStyle(fontFamily: 'monospace')),
        ]))),
      SingleChildScrollView(scrollDirection: Axis.horizontal, child: Row(children: [const Padding(padding: EdgeInsets.all(12), child: Text('常用命令')), for (final entry in {'进程监控': 'htop', '磁盘空间': 'df -h', '服务日志': 'docker compose logs --tail=100'}.entries) Padding(padding: const EdgeInsets.all(4), child: ActionChip(label: Text(entry.key), onPressed: controller == null ? null : () { controller.text = entry.value; controller.selection = TextSelection.collapsed(offset: controller.text.length); }))])),
      if (mobile) SingleChildScrollView(scrollDirection: Axis.horizontal, child: Row(children: [for (final key in ['Esc', 'Tab', 'Ctrl', 'Alt', '↑', '↓']) TextButton(onPressed: () => notice('辅助键将在真实终端接入后启用'), child: Text(key))])),
      const SizedBox(height: 36, child: Padding(padding: EdgeInsets.symmetric(horizontal: 16), child: Row(children: [Text('未连接', style: TextStyle(fontSize: 11)), Spacer(), Text('WebDAV 未配置  ·  UTF-8', style: TextStyle(fontSize: 11, color: Colors.white54))]))),
    ]);
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, constraints) {
    final mobile = constraints.maxWidth < 700;
    return Scaffold(
      appBar: AppBar(
        leading: mobile && mobileTerminal ? IconButton(icon: const Icon(Icons.arrow_back), tooltip: '返回主机列表', onPressed: () => setState(() => mobileTerminal = false)) : null,
        title: Text(mobile && mobileTerminal ? selected?.name ?? '终端' : 'PocketSSH · 工作空间'),
        actions: [IconButton(tooltip: '快速连接', icon: const Icon(Icons.add), onPressed: quickConnect), IconButton(tooltip: '同步', icon: const Icon(Icons.sync), onPressed: () => notice('WebDAV 同步尚未实现'))],
      ),
      body: mobile ? (mobileTerminal ? terminal(true) : hostList(true)) : Row(children: [SizedBox(width: 250, child: hostList(false)), Expanded(child: terminal(false))]),
      floatingActionButton: mobile && !mobileTerminal ? FloatingActionButton(onPressed: quickConnect, tooltip: '快速连接', child: const Icon(Icons.add)) : null,
    );
  });
}
