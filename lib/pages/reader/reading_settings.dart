part of pica_reader;

void showSettings(BuildContext context) {
  if (UiMode.m1(context)) {
    showModalBottomSheet(
        context: context,
        useRootNavigator: true,
        builder: (_) => const ReadingSettings());
  } else {
    showSideBar(context, const ReadingSettings(),
        useSurfaceTintColor: true, width: 450);
  }
}

class ReadingSettings extends StatefulWidget {
  const ReadingSettings({super.key});
  @override
  State<ReadingSettings> createState() => _ReadingSettingsState();
}

class _ReadingSettingsState extends State<ReadingSettings> {
  bool onlyThisBook = true;
  bool saving = false;
  int view = 0;
  final _sliderDrafts = <int, double>{};
  static const modes = [
    '从左至右',
    '从右至左',
    '从上至下',
    '从上至下(连续)',
    '双页',
    '双页(反向)',
  ];
  ComicReadingPageLogic get logic =>
      StateController.find<ComicReadingPageLogic>();
  reader_settings.ReaderSettings get settings =>
      reader_settings.ReaderSettings.instance;

  String value(int index) => settings.get(index,
      source: onlyThisBook ? logic.data.sourceKey : null,
      book: onlyThisBook ? logic.data.id : null);

  @override
  void initState() {
    super.initState();
    settings.addListener(_refresh);
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    settings.removeListener(_refresh);
    super.dispose();
  }

  Future<void> _change(Future<void> Function() operation) async {
    if (saving) return;
    setState(() => saving = true);
    try {
      await operation();
    } catch (_) {
      if (mounted) showToast(message: '无法保存阅读设置'.tl);
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  void save(int index, String next) =>
      unawaited(_change(() => settings.save(index, next,
          source: onlyThisBook ? logic.data.sourceKey : null,
          book: onlyThisBook ? logic.data.id : null)));

  Future<void> _enhancement() async {
    final preview = logic.readerDisplay.snapshot();
    final source = onlyThisBook ? logic.data.sourceKey : null;
    final book = onlyThisBook ? logic.data.id : null;
    try {
      await showDialog<void>(
          context: context,
          builder: (_) => ImageEnhancementDialog(
              initial: ImageEnhancementSettings.decode(
                  value(ImageEnhancementSettings.index)),
              preview: preview,
              enhancer: logic.readerDisplay.enhancer,
              onSave: (next) => settings.save(
                  ImageEnhancementSettings.index, next.encode(),
                  source: source, book: book)));
    } finally {
      preview?.dispose();
    }
  }

  Widget toggle(String title, IconData icon, int index) => SwitchListTile(
      secondary: Icon(icon),
      title: Text(title.tl),
      value: value(index) == '1',
      onChanged: saving ? null : (enabled) => save(index, enabled ? '1' : '0'));

  Widget select(String title, IconData icon, int index, List<String> options) =>
      ListTile(
          leading: Icon(icon),
          title: Text(title.tl),
          trailing: AbsorbPointer(
              absorbing: saving,
              child: Select(
                  key: ValueKey((onlyThisBook, index, value(index), saving)),
                  initialValue: int.parse(value(index)),
                  values: options.map((item) => item.tl).toList(),
                  onChange: (int next) {
                    if (!saving) save(index, next.toString());
                  })));

  Widget slider(String title, int index, int max, String suffix) {
    final min = index == 40 ? 0 : 1;
    final current = _sliderDrafts[index] ?? int.parse(value(index)).toDouble();
    return ListTile(
        leading:
            Icon(index == 33 ? Icons.timer_outlined : Icons.touch_app_outlined),
        title: Text(title.tl),
        subtitle: Slider(
            min: min.toDouble(),
            max: max.toDouble(),
            divisions: max - min,
            value: current.clamp(min, max).toDouble(),
            onChanged: saving
                ? null
                : (next) => setState(() => _sliderDrafts[index] = next),
            onChangeEnd: saving
                ? null
                : (next) {
                    setState(() => _sliderDrafts.remove(index));
                    save(index, next.round().toString());
                  }),
        trailing:
            SizedBox(width: 48, child: Text('${current.round()}$suffix')));
  }

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
        padding: EdgeInsets.only(bottom: MediaQuery.of(context).padding.bottom),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
              leading: view == 0
                  ? const Icon(Icons.settings_outlined)
                  : IconButton(
                      tooltip: '返回'.tl,
                      icon: const Icon(Icons.arrow_back),
                      onPressed: () => setState(() => view = 0)),
              title: Text((view == 1
                      ? '阅读模式'
                      : view == 2
                          ? '设置分流'
                          : '阅读设置')
                  .tl)),
          if (saving) const LinearProgressIndicator(),
          if (view == 1)
            ...List.generate(
                modes.length,
                (index) => RadioListTile<int>(
                    title: Text(modes[index].tl),
                    value: index + 1,
                    groupValue: int.parse(value(9)),
                    onChanged:
                        saving ? null : (next) => save(9, next!.toString())))
          else if (view == 2)
            ListTile(
                leading: const Icon(Icons.refresh),
                title: Text('重启阅读器'.tl),
                onTap: saving
                    ? null
                    : () {
                        App.globalBack();
                        logic.refresh_();
                      })
          else ...[
            ListTile(
                leading: const Icon(Icons.tune),
                title: Text('设置范围'.tl),
                trailing: AbsorbPointer(
                    absorbing: saving,
                    child: Select(
                        initialValue: onlyThisBook ? 0 : 1,
                        values: ['当前漫画'.tl, '全局默认'.tl],
                        onChange: (int next) {
                          if (!saving)
                            setState(() {
                              onlyThisBook = next == 0;
                              _sliderDrafts.clear();
                            });
                        }))),
            if (onlyThisBook &&
                settings.hasOverrides(logic.data.sourceKey, logic.data.id))
              ListTile(
                  leading: const Icon(Icons.restore),
                  title: Text('恢复跟随全局'.tl),
                  onTap: saving
                      ? null
                      : () => unawaited(_change(() => settings.reset(
                          logic.data.sourceKey, logic.data.id)))),
            ListTile(
                leading: const Icon(Icons.chrome_reader_mode),
                title: Text('阅读模式'.tl),
                subtitle: Text(modes[int.parse(value(9)) - 1].tl),
                trailing: const Icon(Icons.chevron_right),
                onTap: saving ? null : () => setState(() => view = 1)),
            if (['5', '6'].contains(value(9)))
              toggle('首页显示单张图片', Icons.auto_awesome_motion,
                  ReaderSettingsData.firstPageIndex),
            toggle('点按翻页', Icons.touch_app_outlined, 0),
            if (value(0) == '1') slider('点按翻页识别范围', 40, 50, '%'),
            toggle('反转点按翻页', Icons.swap_horiz, 70),
            if (App.isAndroid) toggle('使用音量键翻页', Icons.volume_mute, 7),
            slider('自动翻页时间间隔', 33, 60, 's'),
            toggle('宽屏时显示控制按钮', Icons.control_camera, 4),
            if (App.isAndroid) toggle('保持屏幕常亮', Icons.screenshot_outlined, 14),
            toggle('深色模式下降低图片亮度', Icons.brightness_4, 18),
            toggle('使用深色背景', Icons.dark_mode, 81),
            toggle(
                '显示时间和电量', Icons.battery_std, ReaderSettingsData.statusIndex),
            ListTile(
                leading: const Icon(Icons.auto_fix_high),
                title: Text('图片增强'.tl),
                trailing: const Icon(Icons.chevron_right),
                onTap: saving ? null : () => unawaited(_enhancement())),
            if (App.isAndroid)
              select(
                  '固定屏幕方向', Icons.screen_lock_rotation, 76, ['禁用', '横屏', '竖屏']),
            if (value(9) != '4')
              select('图片缩放', Icons.fit_screen_outlined, 41,
                  ['容纳', '适应宽度', '适应高度']),
            ListTile(
                leading: const Icon(Icons.image_outlined),
                title: Text('图片预加载'.tl),
                trailing: AbsorbPointer(
                    absorbing: saving,
                    child: Select(
                        key: ValueKey((onlyThisBook, value(28), saving)),
                        initialValue: ['0', '1', '2', '3', '4', '5', '10', '15']
                            .indexOf(value(28)),
                        values: const [
                          '0',
                          '1',
                          '2',
                          '3',
                          '4',
                          '5',
                          '10',
                          '15'
                        ],
                        onChange: (int next) {
                          if (!saving)
                            save(
                                28,
                                [
                                  '0',
                                  '1',
                                  '2',
                                  '3',
                                  '4',
                                  '5',
                                  '10',
                                  '15'
                                ][next]);
                        }))),
            toggle('双击缩放', Icons.zoom_out_map, 49),
            if (value(9) == '4')
              toggle('限制图片最大显示宽度', Icons.width_normal_sharp, 43),
            toggle('长按缩放', Icons.zoom_in, 55),
            toggle('显示页面信息', Icons.insert_drive_file_outlined, 57),
            if (!logic.data.downloaded &&
                (logic.data.type == ReadingType.picacg ||
                    logic.data.type == ReadingType.jm))
              ListTile(
                  leading: const Icon(Icons.account_tree_sharp),
                  title: Text('设置分流'.tl),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: saving ? null : () => setState(() => view = 2)),
          ],
        ]));
  }
}
