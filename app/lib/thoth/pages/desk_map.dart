import 'dart:async';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:omi/thoth/room_provider.dart';
import 'localization_page.dart';

class DeskMap extends StatefulWidget {
  const DeskMap(this.room, {super.key, this.full = false});
  final RoomProvider room;
  final bool full;
  @override
  State<DeskMap> createState() => _DeskState();
}

class _DeskState extends State<DeskMap> {
  bool zoom = false, ready = false, saved = false, loading = false, posting = false, radarOn = false;
  double width = 4.5, depth = 4.5, desk = 1.5, front = 0;
  String status = 'Checking Room1…';
  Timer? timer;
  Map? track;
  List<Map> history = [];
  DateTime? last;
  DateTime radarAt = DateTime.now();
  late SharedPreferences prefs;
  String get key => 'room1.desk.v1';
  @override
  void initState() {
    super.initState();
    init();
  }

  Future<void> init() async {
    prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    final values = prefs.getStringList(key);
    if (values != null) {
      final v = values.map(double.parse).toList();
      width = v[0];
      depth = v[1];
      desk = v[2];
      front = v[3];
      saved = true;
    }
    setState(() => ready = true);
    if (widget.full && widget.room.isConfigured) unawaited(startRadar());
    poll();
    timer = Timer.periodic(Duration(milliseconds: widget.full ? 250 : 1500), (_) {
      if (last != null && DateTime.now().difference(last!).inMilliseconds > 1600 && track != null) {
        setState(() {
          track = null;
          status = 'Waiting for a fresh detection';
        });
      }
      if (ModalRoute.of(context)?.isCurrent ?? true) poll();
    });
  }

  Future<void> startRadar() async {
    try {
      await widget.room.client.radar(true);
      radarOn = true;
    } catch (e) {
      if (mounted) setState(() => status = 'Radar did not start • $e');
    }
  }

  Future<void> poll() async {
    if (loading || !mounted) return;
    if (!widget.room.isConfigured) {
      if (status != 'Link Room1 to see live positions')
        setState(() {
          track = null;
          status = 'Link Room1 to see live positions';
        });
      return;
    }
    loading = true;
    try {
      final data = await widget.room.client.localization({'op': 'live'}).timeout(const Duration(seconds: 3));
      if (!mounted) return;
      if (widget.full && data['status'] == 'No fresh radar frames' && DateTime.now().difference(radarAt).inSeconds >= 5) {
        radarAt = DateTime.now();
        unawaited(startRadar());
      }
      final dims = data['dimensions_m'];
      final matches = dims is List && dims[0] == width && dims[1] == depth;
      final observed = (data['tracks'] as List? ?? []).whereType<Map>().where((e) => e['observed'] == true);
      setState(() {
        track = matches && observed.isNotEmpty ? observed.first : null;
        last = DateTime.now();
        status = !matches ? 'Send the room dimensions to Room1' : data['status'] ?? 'Waiting for radar';
        history = matches ? (data['history'] as List? ?? []).whereType<Map>().toList() : [];
      });
    } catch (e) {
      if (mounted)
        setState(() {
          track = null;
          status = 'Room1 unavailable • check connection';
        });
    } finally {
      loading = false;
    }
  }

  Future<void> edit() async {
    final form = GlobalKey<FormState>();
    final v = [width, depth, desk, front];
    final result = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
                title: const Text('Desk on the right'),
                content: SingleChildScrollView(
                    child: Form(
                        key: form,
                        child: Column(mainAxisSize: MainAxisSize.min, children: [
                          const Text(
                              'Radar centred on the bottom wall, facing into the room. All measurements in metres.'),
                          for (int i = 0; i < 4; i++)
                            TextFormField(
                                initialValue: v[i].toString(),
                                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                decoration: InputDecoration(
                                    labelText: [
                                  'Room width',
                                  'Room depth',
                                  'Desk area side',
                                  'Desk distance from wall'
                                ][i]),
                                onChanged: (s) => v[i] = double.tryParse(s) ?? double.nan,
                                validator: (_) => !v[i].isFinite || v[i] < (i == 3 ? 0 : .1) || v[i] > 50
                                    ? 'Check measurement'
                                    : i == 2 && (v[2] > v[0] || v[2] + v[3] > v[1])
                                        ? 'Desk must fit inside the room'
                                        : null)
                        ]))),
                actions: [
                  TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
                  FilledButton(
                      onPressed: () {
                        if (form.currentState!.validate()) Navigator.pop(ctx, true);
                      },
                      child: const Text('Save map'))
                ]));
    if (result != true || !mounted) return;
    await prefs.setStringList(key, v.map((x) => x.toString()).toList());
    if (mounted)
      setState(() {
        width = v[0];
        depth = v[1];
        desk = v[2];
        front = v[3];
        saved = true;
        track = null;
        history = [];
      });
  }

  Future<void> send() async {
    setState(() => posting = true);
    try {
      final current = await widget.room.client.localization({'op': 'live'});
      if (!mounted) return;
      if (current['dimensions_m'] != null) {
        final ok = await showDialog<bool>(
            context: context,
            builder: (c) => AlertDialog(
                    title: const Text('Reset existing calibration?'),
                    content: const Text('Replacing the radar pose clears the current calibration.'),
                    actions: [
                      TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
                      TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Replace'))
                    ]));
        if (ok != true) return;
      }
      await widget.room.client.localization({
        'op': 'configure',
        'room_id': 'Room1',
        'dimensions_m': [width, depth],
        'pose': [width / 2, 0, 1.4, 0, 0, 0]
      });
      await poll();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    } finally {
      if (mounted) setState(() => posting = false);
    }
  }

  @override
  void dispose() {
    timer?.cancel();
    if (radarOn) unawaited(widget.room.client.radar(false).catchError((_) {}));
    super.dispose();
  }

  String describe(Map t) {
    final x = (t['x'] as num).toDouble(), y = (t['y'] as num).toDouble();
    final side = x > width * 2 / 3
        ? 'Right'
        : x < width / 3
            ? 'Left'
            : 'Centre';
    final inside = x >= width - desk && x <= width && y >= front && y <= front + desk;
    return '${inside ? "Right desk" : side} • ${(x - width / 2).toStringAsFixed(2)} m lateral, ${y.toStringAsFixed(2)} m forward';
  }

  @override
  Widget build(BuildContext context) {
    if (!ready) return const SizedBox.shrink();
    if (!widget.full)
      return Card(
          child: ListTile(
              leading: const Icon(Icons.map_outlined),
              title: const Text('Room map · Desk zoom'),
              subtitle: Text(track == null ? status : describe(track!)),
              trailing: const Icon(Icons.chevron_right),
              onTap: () =>
                  Navigator.push(context, MaterialPageRoute(builder: (_) => DeskMap(widget.room, full: true)))));
    final left = zoom ? width - desk : 0.0,
        bottom = zoom ? front : 0.0,
        w = zoom ? desk : width,
        h = zoom ? desk : depth;
    return Scaffold(
        appBar: AppBar(title: const Text('Room map')),
        body: ListView(padding: const EdgeInsets.all(16), children: [
          Row(children: [
            Expanded(
                child: Text('${w.toStringAsFixed(1)} × ${h.toStringAsFixed(1)} m',
                    style: Theme.of(context).textTheme.titleMedium)),
            SegmentedButton<bool>(segments: const [
              ButtonSegment(value: false, label: Text('Room')),
              ButtonSegment(value: true, label: Text('Desk'))
            ], selected: {
              zoom
            }, onSelectionChanged: (s) => setState(() => zoom = s.first))
          ]),
          const SizedBox(height: 12),
          AspectRatio(
              aspectRatio: w / h,
              child: LayoutBuilder(builder: (context, c) {
                double x(num a) => (a - left) / w * c.maxWidth;
                double y(num a) => c.maxHeight - (a - bottom) / h * c.maxHeight;
                final t = track;
                return ClipRect(
                    child: Stack(clipBehavior: Clip.hardEdge, children: [
                  Positioned.fill(child: ColoredBox(color: const Color(0xff132632))),
                  for (int i = 1; i <= (w / .5).floor(); i++)
                    Positioned(
                        left: i * .5 / w * c.maxWidth,
                        top: 0,
                        bottom: 0,
                        child: Container(width: 1, color: Colors.white12)),
                  for (int i = 1; i <= (h / .5).floor(); i++)
                    Positioned(
                        bottom: i * .5 / h * c.maxHeight,
                        left: 0,
                        right: 0,
                        child: Container(height: 1, color: Colors.white12)),
                  Positioned(
                      left: x(width - desk),
                      top: y(front + desk),
                      width: desk / w * c.maxWidth,
                      height: desk / h * c.maxHeight,
                      child: Container(
                          padding: const EdgeInsets.all(6),
                          decoration: BoxDecoration(
                              border: Border.all(color: Colors.tealAccent), color: Colors.teal.withAlpha(65)),
                          child: const Text('DESK', style: TextStyle(color: Colors.tealAccent, fontSize: 11)))),
                  if (!zoom)
                    Positioned(
                        bottom: 1,
                        left: x(width / 2) - 16,
                        child: const Icon(Icons.radar, color: Colors.white, size: 32)),
                  if (t != null && t['x'] >= left && t['x'] <= left + w && t['y'] >= bottom && t['y'] <= bottom + h)
                    Positioned(
                        left: x(t['x']) - 16,
                        top: y(t['y']) - 16,
                        child: const CircleAvatar(
                            radius: 16, backgroundColor: Colors.amber, child: Icon(Icons.person, color: Colors.black)))
                ]));
              })),
          const SizedBox(height: 10),
          Text(track == null ? status : describe(track!), style: Theme.of(context).textTheme.titleSmall),
          Text(
              '0.5 m grid • ${saved ? "Saved on this phone" : "Layout preview"} • ${status.contains("Uncalibrated") ? "Uncalibrated radar estimate" : "Live observations only"}'),
          Wrap(spacing: 8, children: [
            TextButton(onPressed: edit, child: Text(saved ? 'Edit map' : 'Create map')),
            TextButton(
                onPressed: saved && !posting && widget.room.isConfigured ? send : null,
                child: const Text('Send to Room1')),
            TextButton(
                onPressed: () =>
                    Navigator.push(context, MaterialPageRoute(builder: (_) => LocalizationPage(widget.room))),
                child: const Text('Calibrate'))
          ]),
          const Divider(),
          Text('Position timeline', style: Theme.of(context).textTheme.titleMedium),
          if (history.isEmpty) const Text('No recorded detections yet.'),
          for (final t in history.reversed.take(30))
            ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(describe(t)),
                subtitle: Text(
                    '${DateTime.parse(t["ts"]).toLocal().toString().substring(0, 16)} • ${t["calibrated"] == true ? "calibrated" : "estimate"}'))
        ]));
  }
}
