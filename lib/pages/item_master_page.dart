part of '../main.dart';

// ─────────────────────────────────────────────
// 商品マスタ管理ページ
// ─────────────────────────────────────────────

class ItemMasterPage extends StatelessWidget {
  const ItemMasterPage({super.key});

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 3,
      child: Scaffold(
        backgroundColor: const Color(0xFFFFF7FF),
        appBar: AppBar(
          title: const Text('商品マスタ管理'),
          bottom: const TabBar(
            tabs: [
              Tab(text: '商品'),
              Tab(text: 'テスター'),
              Tab(text: '備品'),
            ],
          ),
        ),
        body: SafeArea(
          child: TabBarView(
            children: [
              _ItemMasterTab(
                docId: 'org_${AppSession.orgId}__products',
                label: '商品',
              ),
              _ItemMasterTab(
                docId: 'org_${AppSession.orgId}__testers',
                label: 'テスター',
              ),
              _ItemMasterTab(
                docId: 'org_${AppSession.orgId}__equipments',
                label: '備品',
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ItemMasterTab extends StatefulWidget {
  const _ItemMasterTab({required this.docId, required this.label});

  final String docId;
  final String label;

  @override
  State<_ItemMasterTab> createState() => _ItemMasterTabState();
}

class _ItemMasterTabState extends State<_ItemMasterTab>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;
  List<Map<String, dynamic>> _rawItems = [];
  List<LegacyItem> _items = [];
  bool _loading = true;
  String? _error;
  String _query = '';
  int _maxItems = 10;

  String get _masterSuffix => switch (widget.label) {
    '商品' => 'products',
    'テスター' => 'testers',
    '備品' => 'equipments',
    _ => '',
  };

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final stopwatch = Stopwatch()..start();
      final masterFuture = _loadMasterDocument(_masterSuffix);
      final limitsFuture = _loadOrgItemLimits();
      final masterDocument = await masterFuture;
      final limits = await limitsFuture;
      final rawItems = _rawMasterItems(
        masterDocument,
      ).map((item) => Map<String, dynamic>.from(item)).toList();
      final maxItems = limits.forLabel(widget.label);
      stopwatch.stop();
      debugPrint(
        'ItemMasterPage(${widget.label}) load: ${stopwatch.elapsedMilliseconds}ms',
      );
      if (!mounted) return;
      setState(() {
        _rawItems = rawItems;
        _items = _sorted(rawItems);
        _maxItems = maxItems > 0 ? maxItems : 10;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  List<LegacyItem> _sorted(List<Map<String, dynamic>> raw) {
    final items = raw
        .map((m) => LegacyItem.fromMap(m))
        .where((i) => i.id.isNotEmpty)
        .toList();
    items.sort((a, b) {
      if (a.code.isEmpty && b.code.isEmpty) {
        return _naturalCompare(a.name, b.name);
      }
      if (a.code.isEmpty) return 1;
      if (b.code.isEmpty) return -1;
      final c = _naturalCompare(a.code, b.code);
      return c != 0 ? c : _naturalCompare(a.name, b.name);
    });
    return items;
  }

  /// 品番を確認するマスタは商品とテスターの組、備品は備品だけを読む。
  List<String> get _planDocs =>
      masterPair.contains(_masterSuffix) ? masterPair : [_masterSuffix];

  void _showRows(MasterSaveResult result) {
    final rows = result.docs[_masterSuffix];
    if (rows == null) return;
    setState(() {
      _rawItems = [
        for (final row in rows.whereType<Map>()) Map<String, dynamic>.from(row),
      ];
      _items = _sorted(_rawItems);
    });
  }

  void _showSnack(String message, [Color? color]) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message), backgroundColor: color));
  }

  Future<Map<String, dynamic>?> _showItemDialog({
    String? initialCode,
    String? initialName,
    int initialTaxExcludedPrice = 0,
    bool initialReducedTax = false,
    bool nameOnly = false,
    bool? adding,
  }) async {
    final codeCtrl = TextEditingController(text: initialCode ?? '');
    final nameCtrl = TextEditingController(text: initialName ?? '');
    final priceCtrl = TextEditingController(
      text: initialTaxExcludedPrice > 0
          ? initialTaxExcludedPrice.toString()
          : '',
    );
    var reducedTax = initialReducedTax;
    final showPriceFields = widget.label == '商品' || widget.label == 'テスター';
    final isNew = adding ?? initialName == null;
    return showDialog<Map<String, dynamic>>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(
            isNew
                ? '${widget.label}を追加'
                : nameOnly
                ? '${widget.label}名を編集'
                : '${widget.label}を編集',
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: codeCtrl,
                  enabled: !nameOnly,
                  decoration: const InputDecoration(
                    labelText: 'コード',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: nameCtrl,
                  autofocus: true,
                  decoration: const InputDecoration(
                    labelText: '名前 *',
                    border: OutlineInputBorder(),
                  ),
                ),
                if (showPriceFields && !nameOnly) ...[
                  const SizedBox(height: 12),
                  TextField(
                    controller: priceCtrl,
                    keyboardType: TextInputType.number,
                    onChanged: (_) => setDialogState(() {}),
                    decoration: const InputDecoration(
                      labelText: '税抜価格',
                      prefixText: '￥',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Builder(
                    builder: (_) {
                      final price = inventoryIntValue(priceCtrl.text);
                      final taxRate = reducedTax ? 8 : 10;
                      final included = (price * (100 + taxRate) / 100).round();
                      return Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          price > 0
                              ? '税込価格：￥${included.toString().replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (_) => ',')}（$taxRate%）'
                              : '税込価格：未設定',
                          style: TextStyle(
                            color: Colors.grey.shade700,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      );
                    },
                  ),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    value: reducedTax,
                    onChanged: (value) {
                      setDialogState(() {
                        reducedTax = value == true;
                      });
                    },
                    title: const Text('軽減税率（8%）'),
                    subtitle: const Text('チェックなしは10%で計算'),
                    controlAffinity: ListTileControlAffinity.leading,
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('キャンセル'),
            ),
            ElevatedButton(
              onPressed: () {
                final name = nameCtrl.text.trim();
                if (name.isEmpty) return;
                Navigator.of(ctx).pop({
                  'code': codeCtrl.text.trim(),
                  'name': name,
                  'taxExcludedPrice': inventoryIntValue(priceCtrl.text),
                  'reducedTax': reducedTax,
                });
              },
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _addItem() async {
    if (_rawItems.length >= _maxItems) {
      _showSnack('${widget.label}マスタの上限（$_maxItems件）に達しています', Colors.orange);
      return;
    }
    final hasPriceFields = widget.label == '商品' || widget.label == 'テスター';
    final newId = FirebaseFirestore.instance.collection('_').doc().id;
    Map<String, dynamic>? input;
    // 保存しなかった場合は、入力した内容のまま直せるように開き直す。
    while (mounted) {
      input = await _showItemDialog(
        initialCode: input?['code'] as String?,
        initialName: input?['name'] as String?,
        initialTaxExcludedPrice: inventoryIntValue(input?['taxExcludedPrice']),
        initialReducedTax: input?['reducedTax'] == true,
        adding: true,
      );
      if (input == null || !mounted) return;
      final item = <String, dynamic>{
        'id': newId,
        'code': input['code'],
        'name': input['name'],
        if (hasPriceFields)
          'taxExcludedPrice': inventoryIntValue(input['taxExcludedPrice']),
        if (hasPriceFields) 'reducedTax': input['reducedTax'] == true,
      };
      try {
        final result = await saveWithMasterConfirmation(
          context,
          (approved) => runAppMasterPlan(
            _planDocs,
            planAddMaster(
              _masterSuffix,
              item,
              maxItems: _maxItems,
              approved: approved,
            ),
          ),
        );
        if (!mounted) return;
        if (result.saved) {
          _showRows(result);
          _showSnack('${item['name']} を追加しました', Colors.green);
          return;
        }
        if (result.message.isNotEmpty) {
          _showSnack(result.message, Colors.orange);
        }
        if (result.status == MasterSaveStatus.limit) return;
      } catch (e) {
        _showSnack('追加失敗: $e', Colors.red);
        return;
      }
    }
  }

  Future<void> _editItem(LegacyItem item) async {
    final nameOnly = !AppSession.isAdmin && !AppSession.isSuperAdmin;
    final hasPriceFields = widget.label == '商品' || widget.label == 'テスター';
    Map<String, dynamic>? input;
    while (mounted) {
      input = await _showItemDialog(
        initialCode: input?['code'] as String? ?? item.code,
        initialName: input?['name'] as String? ?? item.name,
        initialTaxExcludedPrice: input == null
            ? item.taxExcludedPrice
            : inventoryIntValue(input['taxExcludedPrice']),
        initialReducedTax: input == null
            ? item.reducedTax
            : input['reducedTax'] == true,
        nameOnly: nameOnly,
      );
      if (input == null || !mounted) return;
      final reducedTax = input['reducedTax'] == true;
      // 名前だけ編集できる人の保存では、名前以外を変えない。
      final fields = <String, dynamic>{
        'name': input['name'],
        if (!nameOnly) 'code': input['code'],
        if (!nameOnly && hasPriceFields) ...{
          'taxExcludedPrice': inventoryIntValue(input['taxExcludedPrice']),
          'reducedTax': reducedTax,
          'taxRate': reducedTax ? 8 : 10,
        },
      };
      try {
        final result = await saveWithMasterConfirmation(
          context,
          (approved) => runAppMasterPlan(
            _planDocs,
            planEditMaster(_masterSuffix, item.id, fields, approved: approved),
          ),
        );
        if (!mounted) return;
        if (result.saved) {
          _showRows(result);
          _showSnack('${input['name']} を更新しました', Colors.green);
          return;
        }
        if (result.message.isNotEmpty) {
          _showSnack(result.message, Colors.orange);
        }
        if (result.status == MasterSaveStatus.missing) {
          await _load();
          return;
        }
      } catch (e) {
        _showSnack('更新失敗: $e', Colors.red);
        return;
      }
    }
  }

  Future<void> _toggleDiscontinued(LegacyItem item) async {
    final newVal = !item.discontinued;
    try {
      final result = await runAppMasterPlan(
        _planDocs,
        planEditMaster(_masterSuffix, item.id, {'discontinued': newVal}),
      );
      if (!mounted) return;
      if (!result.saved) {
        _showSnack(result.message, Colors.orange);
        await _load();
        return;
      }
      _showRows(result);
      _showSnack(
        newVal ? '「${item.name}」を販売終了にしました' : '「${item.name}」の販売終了を解除しました',
      );
    } catch (e) {
      _showSnack('更新失敗: $e', Colors.red);
    }
  }

  String _csvCell(Object? value) {
    final text = (value ?? '').toString();
    final escaped = text.replaceAll('"', '""');
    return '"$escaped"';
  }

  Future<void> _exportCsv() async {
    final hasPriceFields = widget.label == '商品' || widget.label == 'テスター';
    final rows = <List<Object?>>[
      [
        '種別',
        '商品ID',
        '商品コード',
        '商品名',
        '税抜価格',
        '税率',
        '税込価格',
        '販売終了',
        'TANOMU取込メモ',
      ],
    ];

    for (final item in _items) {
      rows.add([
        widget.label,
        item.id,
        item.code,
        item.name,
        hasPriceFields && item.taxExcludedPrice > 0
            ? item.taxExcludedPrice
            : '',
        hasPriceFields ? (item.reducedTax ? '8%' : '10%') : '',
        hasPriceFields && item.taxExcludedPrice > 0
            ? (item.taxExcludedPrice * (100 + (item.reducedTax ? 8 : 10)) / 100)
                  .round()
            : '',
        item.discontinued ? 'TRUE' : 'FALSE',
        item.discontinued ? '販売終了商品のため取込対象外または無効化候補' : '',
      ]);
    }

    final csv = rows.map((row) => row.map(_csvCell).join(',')).join('\r\n');
    final bytes = utf8.encode('\ufeff$csv');
    final blob = html.Blob([bytes], 'text/csv;charset=utf-8');
    final url = html.Url.createObjectUrlFromBlob(blob);
    final now = DateTime.now();
    final stamp =
        '${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}_${now.hour.toString().padLeft(2, '0')}${now.minute.toString().padLeft(2, '0')}';
    final safeLabel = widget.label.replaceAll(
      RegExp(r'[^\w\u3040-\u30ff\u3400-\u9fff]+'),
      '_',
    );
    html.AnchorElement(href: url)
      ..download = '商品マスタ_${safeLabel}_$stamp.csv'
      ..click();
    html.Url.revokeObjectUrl(url);

    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('${widget.label}マスタCSVを出力しました'),
        backgroundColor: Colors.green,
      ),
    );
  }

  Future<void> _deleteItem(LegacyItem item) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('削除しますか？'),
        content: Text('「${item.name}」を削除します。\n各店舗の在庫データはそのまま残ります。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('キャンセル'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
            ),
            child: const Text('削除'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    try {
      final result = await runAppMasterPlan([
        _masterSuffix,
      ], planDeleteMaster(_masterSuffix, item.id));
      if (!mounted) return;
      _showRows(result);
      _showSnack('${item.name} を削除しました', Colors.orange);
    } catch (e) {
      _showSnack('削除失敗: $e', Colors.red);
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          children: [
            SelectableText('読み取りエラー\n\n$_error'),
            const SizedBox(height: 16),
            ElevatedButton(onPressed: _load, child: const Text('再読み込み')),
          ],
        ),
      );
    }

    final filtered = _items.where((item) {
      final q = _query.trim().toLowerCase();
      if (q.isEmpty) return true;
      return item.name.toLowerCase().contains(q) ||
          item.code.toLowerCase().contains(q);
    }).toList();

    return Column(
      children: [
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.all(16),
            itemCount: 3 + filtered.length,
            itemBuilder: (context, index) {
              if (index == 0) {
                return TextField(
                  decoration: const InputDecoration(
                    prefixIcon: Icon(Icons.search),
                    hintText: '検索...',
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (v) => setState(() => _query = v),
                );
              }
              if (index == 1) return const SizedBox(height: 12);
              if (index == 2) {
                return Card(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                '${widget.label}数',
                                style: const TextStyle(fontSize: 16),
                              ),
                            ),
                            Text(
                              '${_items.length} / $_maxItems 件',
                              style: const TextStyle(
                                fontSize: 20,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        OutlinedButton.icon(
                          onPressed: _items.isEmpty ? null : _exportCsv,
                          icon: const Icon(Icons.download),
                          label: Text('${widget.label}マスタCSV出力'),
                        ),
                      ],
                    ),
                  ),
                );
              }

              final item = filtered[index - 3];
              return Card(
                color: item.discontinued ? Colors.grey.shade100 : null,
                child: ListTile(
                  leading: CircleAvatar(
                    backgroundColor: item.discontinued
                        ? Colors.grey.shade300
                        : null,
                    child: Text(
                      item.code.isEmpty ? '-' : item.code,
                      style: TextStyle(
                        fontSize: 12,
                        color: item.discontinued ? Colors.grey : null,
                      ),
                    ),
                  ),
                  title: Row(
                    children: [
                      Expanded(
                        child: Text(
                          item.name,
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            color: item.discontinued ? Colors.grey : null,
                            decoration: item.discontinued
                                ? TextDecoration.lineThrough
                                : null,
                          ),
                        ),
                      ),
                      if (item.discontinued)
                        Container(
                          margin: const EdgeInsets.only(left: 4),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.grey.shade400,
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: const Text(
                            '販売終了',
                            style: TextStyle(fontSize: 10, color: Colors.white),
                          ),
                        ),
                    ],
                  ),
                  subtitle: Text(
                    (widget.label == '商品' || widget.label == 'テスター')
                        ? 'コード: ${item.code} / 税抜: ${item.taxExcludedPrice > 0 ? '￥${item.taxExcludedPrice}' : '未設定'} / 税率: ${item.reducedTax ? '8%' : '10%'}'
                        : 'コード: ${item.code}',
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        tooltip: item.discontinued ? '販売終了を解除' : '販売終了にする',
                        icon: Icon(
                          item.discontinued ? Icons.replay : Icons.block,
                          color: item.discontinued
                              ? Colors.green
                              : Colors.orange,
                        ),
                        onPressed: () => _toggleDiscontinued(item),
                      ),
                      IconButton(
                        icon: const Icon(Icons.edit),
                        onPressed: () => _editItem(item),
                      ),
                      if (AppSession.isAdmin) ...[
                        IconButton(
                          icon: const Icon(
                            Icons.delete_outline,
                            color: Colors.red,
                          ),
                          onPressed: () => _deleteItem(item),
                        ),
                      ],
                    ],
                  ),
                ),
              );
            },
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
          child: SizedBox(
            width: double.infinity,
            height: 52,
            child: ElevatedButton.icon(
              onPressed: _rawItems.length >= _maxItems ? null : _addItem,
              icon: const Icon(Icons.add),
              label: Text(
                '${widget.label}を追加',
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
