part of 'main.dart';

extension Devices on _Desk {
  Widget devices(bool wide) {
    final colors = Theme.of(context).colorScheme;
    final online = m.online;
    final activeColor =
        colors.brightness == Brightness.dark ? const Color(0xff5bdaba) : green;
    final addressHere = online && MediaQuery.sizeOf(context).width < 620;
    final count = m.peers.length;
    final manual = TextButton(
        onPressed: () => run(() async {
              final addr = await ask('手动连接', 'IP:端口');
              if (addr != null) await sendTo(address: addr);
            }),
        child: const Text('手动连接'));
    final enable = FilledButton.tonalIcon(
        style: FilledButton.styleFrom(
            backgroundColor: colors.primary.withValues(alpha: .11),
            foregroundColor: colors.primary,
            minimumSize: const Size(126, 40),
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(11))),
        onPressed: busy ? null : toggle,
        icon: const Icon(Icons.power_settings_new_rounded, size: 18),
        label: const Text('开启通道'));
    return Material(
        color: colors.surface,
        shape: RoundedRectangleBorder(
            borderRadius: radius,
            side: BorderSide(color: colors.outlineVariant)),
        child: SizedBox(
            width: wide ? 264 : null,
            height: wide
                ? null
                : (count > 0 ? 136.0 : 104.0) + (addressHere ? 32 : 0),
            child: Padding(
                padding: EdgeInsets.symmetric(
                    horizontal: wide ? 18 : 14, vertical: wide ? 14 : 6),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                          height: 44,
                          child: Row(children: [
                            Text('附近设备',
                                style: TextStyle(
                                    fontSize: wide ? 17 : 16,
                                    fontWeight: FontWeight.w600)),
                            if (count > 0) ...[
                              const SizedBox(width: 8),
                              Text('$count',
                                  style: TextStyle(
                                      color: colors.primary,
                                      fontWeight: FontWeight.w600)),
                            ],
                            const Spacer(),
                            if (online)
                              manual
                            else if (!wide)
                              TextButton(
                                  onPressed: busy ? null : toggle,
                                  child: const Text('开启通道')),
                          ])),
                      if (addressHere)
                        SizedBox(
                            height: 32,
                            child: TextButton.icon(
                                style: TextButton.styleFrom(
                                    padding: EdgeInsets.zero),
                                onPressed: copyAddress,
                                icon: const Icon(Icons.copy_rounded, size: 14),
                                label: Text(m.address!,
                                    style: const TextStyle(fontSize: 13)))),
                      if (wide) const Divider(height: 16),
                      Expanded(
                          child: count > 0
                              ? ListView.separated(
                                  scrollDirection:
                                      wide ? Axis.vertical : Axis.horizontal,
                                  padding:
                                      const EdgeInsets.symmetric(vertical: 3),
                                  itemCount: count,
                                  separatorBuilder: (_, __) =>
                                      const SizedBox(width: 9, height: 10),
                                  itemBuilder: (_, i) {
                                    final peer = m.peers[i];
                                    return _PeerCard(
                                        key: ValueKey(peer['addr']),
                                        wide: wide,
                                        peer: peer,
                                        send: (paths) => run(() => sendTo(
                                            address: peer['addr'],
                                            files: paths)));
                                  })
                              : wide
                                  ? Center(
                                      child: SingleChildScrollView(
                                          child: Column(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                          CustomPaint(
                                            size: const Size(96, 68),
                                            painter: _DeviceArt(
                                                colors.surface,
                                                online
                                                    ? activeColor
                                                    : colors.primary),
                                          ),
                                          const SizedBox(height: 20),
                                          Text(online ? '正在查找设备' : '连接附近设备',
                                              style: const TextStyle(
                                                  fontSize: 16,
                                                  fontWeight: FontWeight.w600)),
                                          const SizedBox(height: 8),
                                          Text(
                                              online
                                                  ? '请在另一台设备上打开 FileTrans\n并开启传输通道'
                                                  : '开启通道后，即可发现\n同一局域网内的设备',
                                              textAlign: TextAlign.center,
                                              style: TextStyle(
                                                  fontSize: 13,
                                                  height: 1.65,
                                                  color:
                                                      colors.onSurfaceVariant)),
                                          if (!online) ...[
                                            const SizedBox(height: 20),
                                            enable
                                          ],
                                        ])))
                                  : Row(children: [
                                      Icon(
                                          online
                                              ? Icons.wifi_tethering_rounded
                                              : Icons.devices_rounded,
                                          size: 23,
                                          color: colors.primary),
                                      const SizedBox(width: 10),
                                      Expanded(
                                          child: Text(
                                              online
                                                  ? '正在查找附近设备'
                                                  : '开启通道后可发现同一局域网内的设备',
                                              maxLines: 2,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                  fontSize: 13,
                                                  color: colors
                                                      .onSurfaceVariant))),
                                    ])),
                      if (wide) ...[
                        const Divider(height: 24),
                        Padding(
                            padding: const EdgeInsets.symmetric(vertical: 9),
                            child: Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Icon(
                                      count > 0
                                          ? Icons.drive_file_move_outline
                                          : Icons.lock_outline_rounded,
                                      size: 16,
                                      color: colors.onSurfaceVariant),
                                  const SizedBox(width: 7),
                                  Flexible(
                                      child: Text(
                                          count > 0
                                              ? (Platform.isLinux
                                                  ? '拖放文件到设备即可发送'
                                                  : '点选设备即可发送')
                                              : '口令验证 · 加密传输',
                                          style: TextStyle(
                                              color: colors.onSurfaceVariant,
                                              fontSize: 12))),
                                ])),
                      ],
                    ]))));
  }
}

class _DeviceArt extends CustomPainter {
  const _DeviceArt(this.surface, this.accent);
  final Color surface;
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    Color tint(double amount) => Color.lerp(surface, accent, amount)!;
    Paint gradient(RRect shape, double from, double to) => Paint()
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [tint(from), tint(to)],
      ).createShader(shape.outerRect);

    const screen = RRect.fromLTRBXY(7, 4, 80, 51, 7, 7);
    const phone = RRect.fromLTRBXY(66, 20, 94, 64, 6.5, 6.5);
    canvas.drawRRect(screen, gradient(screen, .10, .30));
    canvas.drawRRect(const RRect.fromLTRBXY(1, 55, 86, 59, 2, 2),
        Paint()..color = tint(.44));

    final arrows = Path()
      ..moveTo(32, 22)
      ..lineTo(52, 22)
      ..moveTo(47, 17)
      ..lineTo(52, 22)
      ..lineTo(47, 27)
      ..moveTo(48, 33)
      ..lineTo(28, 33)
      ..moveTo(33, 28)
      ..lineTo(28, 33)
      ..lineTo(33, 38);
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..strokeWidth = 3.2
      ..color = accent;
    canvas.drawPath(arrows, stroke);

    // Leave a narrow gap where the phone overlaps the screen and base.
    canvas.drawRRect(phone.inflate(3), Paint()..color = surface);
    canvas.drawRRect(phone, gradient(phone, .75, 1));
    canvas.drawLine(
        const Offset(76, 58),
        const Offset(84, 58),
        stroke
          ..color = surface
          ..strokeWidth = 2.3);
  }

  @override
  bool shouldRepaint(_DeviceArt oldDelegate) =>
      oldDelegate.surface != surface || oldDelegate.accent != accent;
}

class _PeerCard extends StatefulWidget {
  const _PeerCard(
      {super.key, required this.peer, required this.wide, required this.send});
  final RowData peer;
  final bool wide;
  final ValueChanged<List<String>?> send;
  @override
  State<_PeerCard> createState() => _PeerCardState();
}

class _PeerCardState extends State<_PeerCard> {
  bool external = false;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final name = widget.peer['name'] as String;
    final current = ModalRoute.isCurrentOf(context) ?? false;
    return DragTarget<Set<String>>(
        onAcceptWithDetails: (d) => widget.send(d.data.toList()),
        builder: (ctx, candidates, _) {
          final active = external || candidates.isNotEmpty;
          return DropTarget(
              enable: Platform.isLinux && current,
              onDragEntered: (_) => setState(() => external = true),
              onDragExited: (_) => setState(() => external = false),
              onDragDone: (d) {
                setState(() => external = false);
                widget.send(d.files.map((f) => f.path).toList());
              },
              child: Material(
                  color: colors.primary.withValues(alpha: active ? .14 : .045),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                      side: BorderSide(
                          color:
                              active ? colors.primary : colors.outlineVariant)),
                  child: InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () => widget.send(null),
                      child: Container(
                          width: widget.wide ? null : 216,
                          padding: const EdgeInsets.symmetric(
                              horizontal: 11, vertical: 10),
                          child: Row(children: [
                            Badge(
                                smallSize: 9,
                                backgroundColor: green,
                                alignment: Alignment.bottomRight,
                                child: Icon(
                                    active
                                        ? Icons.file_upload_outlined
                                        : Icons.devices_rounded,
                                    color: colors.primary,
                                    size: 25)),
                            const SizedBox(width: 12),
                            Expanded(
                                child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                  Tooltip(
                                      message: name,
                                      child: Text(active ? '松开发送' : name,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                              fontSize: 14,
                                              fontWeight: FontWeight.w600))),
                                  const SizedBox(height: 3),
                                  Text(widget.peer['addr'],
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                          fontSize: 12,
                                          color: colors.onSurfaceVariant)),
                                ])),
                            Icon(Icons.chevron_right_rounded,
                                size: 17, color: colors.onSurfaceVariant),
                          ])))));
        });
  }
}
