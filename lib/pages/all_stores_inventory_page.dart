part of '../main.dart';

// ─────────────────────────────────────────────
// 全店舗在庫確認ページ
// ─────────────────────────────────────────────

class _AllStoresData {
  const _AllStoresData({
    required this.stores,
    required this.products,
    required this.testers,
    required this.equipments,
    required this.stocksByStore,
    required this.isRestricted,
  });

  // 閲覧可能な店舗のみに絞り込み済み
  final List<LegacyStore> stores;
  final List<LegacyItem> products;
  final List<LegacyItem> testers;
  final List<LegacyItem> equipments;
  // 種類(products/testers/equipments) → 店舗ID → 品目ID → 在庫数
  final Map<String, Map<String, Map<String, int>>> stocksByStore;
  // 全店舗ではなく、一部の店舗のみに絞り込まれているかどうか（案内バナー表示用）
  final bool isRestricted;
}

class AllStoresInventoryPage extends StatelessWidget {
  const AllStoresInventoryPage({super.key});

  Future<_AllStoresData> _load() async {
    final masterDataFuture = _loadMasterData();
    final results = await Future.wait([
      AppSession.stocksDoc.get(),
      AppSession.stocksV2Doc.get(),
    ]);
    final masterData = await masterDataFuture;

    // Firestore配列順のまま（ソートなし）
    final allStores = List<LegacyStore>.from(masterData.stores);
    final allStoreIds = allStores.map((s) => s.id).toList();
    final viewableIds = AppSession.viewableStoreIds(allStoreIds).toSet();
    final visibleStores = allStores
        .where((s) => viewableIds.contains(s.id))
        .toList();
    final isRestricted = visibleStores.length < allStores.length;

    final stocksData = results[0].data() ?? {};
    final v2Raw = results[1].data() ?? {};
    final v2TMap = (v2Raw['testers'] is Map) ? v2Raw['testers'] as Map : {};
    final v2EMap = (v2Raw['equipments'] is Map)
        ? v2Raw['equipments'] as Map
        : {};

    final stocksByStore = <String, Map<String, Map<String, int>>>{
      'products': {},
      'testers': {},
      'equipments': {},
    };
    for (final store in visibleStores) {
      final byType = _parseStocksByTypeForStore(
        stocksData,
        v2TMap,
        v2EMap,
        store.id,
      );
      for (final entry in byType.entries) {
        stocksByStore[entry.key]![store.id] = entry.value;
      }
    }

    return _AllStoresData(
      stores: visibleStores,
      products: masterData.products,
      testers: masterData.testers,
      equipments: masterData.equipments,
      stocksByStore: stocksByStore,
      isRestricted: isRestricted,
    );
  }

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 3,
      child: Scaffold(
        backgroundColor: const Color(0xFFFFF7FF),
        appBar: AppBar(
          title: const Text('全店舗在庫確認'),
          bottom: const TabBar(
            tabs: [
              Tab(text: '商品'),
              Tab(text: 'テスター'),
              Tab(text: '備品'),
            ],
          ),
        ),
        body: SafeArea(
          child: FutureBuilder<_AllStoresData>(
            future: _load(),
            builder: (context, snapshot) {
              if (snapshot.connectionState != ConnectionState.done) {
                return const Center(child: CircularProgressIndicator());
              }

              if (snapshot.hasError) {
                return Padding(
                  padding: const EdgeInsets.all(24),
                  child: SelectableText('読み取りエラー\n\n${snapshot.error}'),
                );
              }

              final data = snapshot.data;
              if (data == null) {
                return const Center(child: Text('データなし'));
              }

              if (data.stores.isEmpty) {
                return Padding(
                  padding: const EdgeInsets.all(24),
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.error_outline,
                          size: 40,
                          color: Colors.red.shade400,
                        ),
                        const SizedBox(height: 12),
                        const Text(
                          '閲覧できる店舗がありません。\n管理者にお問い合わせください。',
                          textAlign: TextAlign.center,
                        ),
                      ],
                    ),
                  ),
                );
              }

              return Column(
                children: [
                  if (data.isRestricted)
                    Container(
                      width: double.infinity,
                      color: Colors.orange.shade50,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 8,
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.info_outline,
                            size: 18,
                            color: Colors.orange.shade800,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              '閲覧が許可されている店舗のみ表示しています：'
                              '${data.stores.map((s) => s.name).join('、')}',
                              style: TextStyle(
                                fontSize: 12,
                                color: Colors.orange.shade900,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  Expanded(
                    child: TabBarView(
                      children: [
                        _AllStoresItemList(
                          items: data.products,
                          stores: data.stores,
                          stocksByStore: data.stocksByStore['products']!,
                        ),
                        _AllStoresItemList(
                          items: data.testers,
                          stores: data.stores,
                          stocksByStore: data.stocksByStore['testers']!,
                        ),
                        _AllStoresItemList(
                          items: data.equipments,
                          stores: data.stores,
                          stocksByStore: data.stocksByStore['equipments']!,
                        ),
                      ],
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

class _AllStoresItemList extends StatefulWidget {
  const _AllStoresItemList({
    required this.items,
    required this.stores,
    required this.stocksByStore,
  });

  final List<LegacyItem> items;
  final List<LegacyStore> stores;
  final Map<String, Map<String, int>> stocksByStore;

  @override
  State<_AllStoresItemList> createState() => _AllStoresItemListState();
}

class _AllStoresItemListState extends State<_AllStoresItemList> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final filtered = widget.items.where((item) {
      final q = _query.trim().toLowerCase();
      if (q.isEmpty) return true;
      return item.name.toLowerCase().contains(q) ||
          item.code.toLowerCase().contains(q);
    }).toList();

    return ListView.builder(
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
            child: ListTile(
              title: const Text('件数'),
              trailing: Text(
                '${filtered.length} 件',
                style: const TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          );
        }
        return _buildItemCard(filtered[index - 3]);
      },
    );
  }

  Widget _buildItemCard(LegacyItem item) {
    final storeCounts = widget.stores.map((store) {
      final count = widget.stocksByStore[store.id]?[item.id] ?? 0;
      return (store: store, count: count);
    }).toList();

    final total = storeCounts.fold(0, (acc, e) => acc + e.count);

    return Card(
      margin: const EdgeInsets.symmetric(vertical: 4),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    item.name,
                    style: const TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 15,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '合計: $total',
                  style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 16,
                  ),
                ),
              ],
            ),
            Text(
              'コード: ${item.code}',
              style: const TextStyle(color: Colors.grey, fontSize: 12),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                for (final sc in storeCounts)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: sc.count > 0
                          ? Colors.deepPurple.shade50
                          : Colors.grey.shade100,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: sc.count > 0
                            ? Colors.deepPurple.shade200
                            : Colors.grey.shade300,
                      ),
                    ),
                    child: Text(
                      '${_shortStoreName(sc.store.name)}: ${sc.count}',
                      style: TextStyle(
                        fontSize: 13,
                        color: sc.count > 0
                            ? Colors.deepPurple.shade700
                            : Colors.grey,
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
