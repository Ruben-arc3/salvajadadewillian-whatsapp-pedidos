import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';
import 'data/api_client.dart';
import 'data/pos_database.dart';

Future<Map<String, dynamic>> dashboardWithOfflineCache(
  ApiClient api,
  PosDatabase database,
) async {
  final role = await api.role ?? 'CAJERO';
  final key = 'dashboard_$role';
  late Map<String, dynamic> data;
  try {
    data = await api.dashboard();
    await database.saveLocalJson(key, {
      'saved_at': DateTime.now().toUtc().toIso8601String(),
      'data': data,
    });
  } catch (_) {
    final cached = await database.readLocalJson(key);
    final snapshot = cached?['data'];
    data = snapshot is Map<String, dynamic>
        ? {...snapshot, '_offline': true}
        : <String, dynamic>{'_offline': true};
  }
  final events = await database.pendingEvents(limit: 1000);
  final pendingSales = await _pendingSaleRows(database, events);
  final cachedIngredients = await database.allCachedIngredients();
  if (cachedIngredients.isNotEmpty) {
    data['alerts'] = cachedIngredients
        .where((item) => item.quantity <= item.minimum)
        .take(8)
        .map((item) => {
          'id': item.ingredientId,
          'name': item.name,
          'quantity': item.quantity,
          'minimum': item.minimum,
          'unit': item.unit,
        })
        .toList();
  }
  final dashboard = _applyPendingDashboard(
    data,
    events,
    pendingSales,
    await database.getOpenShift(),
  );
  // The outbox only contains unsynced events. Once an event is synchronized,
  // it must still be reflected immediately even if the dashboard aggregate on
  // the server is stale. Sales history is deduplicated against local UUIDs.
  if (role == 'ADMIN') {
    try {
      final history = await salesHistoryWithOfflineCache(
        api: api,
        database: database,
      );
      _reconcileDashboardIncome(dashboard, history);
    } catch (_) {
      // Keep the dashboard and its offline cache usable if history is unavailable.
    }
  } else {
    // Scrub old offline dashboard snapshots too, so a cashier cannot see
    // totals cached by an earlier version of the app.
    final visibleShift = dashboard['open_shift'];
    dashboard['open_shift'] = visibleShift is Map
        ? {
            for (final key in ['id', 'owner_id', 'owner_name', 'abierto_en'])
              if (visibleShift.containsKey(key)) key: visibleShift[key],
          }
        : null;
    dashboard['open_shifts'] = (dashboard['open_shifts'] as List? ?? const [])
        .whereType<Map>()
        .map((row) => {
          for (final key in ['id', 'user_id', 'user_name', 'abierto_en'])
            if (row.containsKey(key)) key: row[key],
        })
        .toList();
    dashboard['income'] = null;
    dashboard['cash_summary'] = null;
    dashboard['sales_by_origin'] = const [];
    dashboard['orders'] = null;
    dashboard['alerts'] = const [];
    await database.saveLocalJson(key, {
      'saved_at': DateTime.now().toUtc().toIso8601String(),
      'data': dashboard,
    });
  }
  return dashboard;
}

Future<Map<String, dynamic>> reportsWithOfflineCache({
  required ApiClient api,
  required PosDatabase database,
  required String start,
  required String end,
  String bucket = 'daily',
}) async {
  final key = 'report_${await api.userId ?? 'user'}_${start}_${end}_$bucket';
  late Map<String, dynamic> report;
  try {
    report = await api.reports(start: start, end: end, bucket: bucket);
    await database.saveLocalJson(key, {
      'saved_at': DateTime.now().toUtc().toIso8601String(),
      'data': report,
    });
  } catch (_) {
    final cached = await database.readLocalJson(key);
    final snapshot = cached?['data'];
    report = snapshot is Map<String, dynamic>
        ? {...snapshot, '_offline': true}
        : <String, dynamic>{
            '_offline': true,
            '_local_only': true,
            'summary': {
              'tickets': 0,
              'ingresos': 0,
              'efectivo': 0,
              'transferencia': 0,
              'costo': 0,
              'gastos': 0,
            },
            'products': <dynamic>[],
            'peak_hours': <dynamic>[],
            'closures': {
              'cierres': 0,
              'faltantes': 0,
              'sobrantes': 0,
              'diferencia_efectivo': 0,
            },
            'sales_by_origin': <dynamic>[],
            'sales_trend': <dynamic>[],
            'payment_methods': <dynamic>[],
            'delivery_modes': <dynamic>[],
            'peak_weekdays': <dynamic>[],
            'categories': <dynamic>[],
            'products_slowest': <dynamic>[],
            'inventory_purchases': {'movements': 0, 'total': 0},
            'expenses_by_payment': <dynamic>[],
            'cost_coverage_pct': 0,
          };
  }
  final events = await database.pendingEvents(limit: 1000);
  final sales = await _pendingSaleRows(database, events);
  final result = _applyPendingReport(report, events, sales, start, end, bucket);
  try {
    final history = await salesHistoryWithOfflineCache(
      api: api,
      database: database,
    );
    _reconcileReportIncome(result, history, start, end);
    if (result['_offline'] == true || result['_local_only'] == true) {
      _rebuildOfflineReportCharts(result, history, start, end, bucket);
    }
  } catch (_) {
    // Retain the report computed from its cache and pending outbox events.
  }
  return result;
}

void _rebuildOfflineReportCharts(
  Map<String, dynamic> report,
  List<Map<String, dynamic>> history,
  String start,
  String end,
  String bucket,
) {
  final selected = history.where((sale) {
    final day = _saleDay(sale);
    return day.isNotEmpty && day.compareTo(start) >= 0 && day.compareTo(end) <= 0;
  }).toList();
  if (selected.isEmpty) return;

  final trend = <String, Map<String, dynamic>>{};
  final hours = <String, Map<String, dynamic>>{};
  final weekdays = <int, Map<String, dynamic>>{};
  final payments = <String, Map<String, dynamic>>{};
  final delivery = <String, Map<String, dynamic>>{};
  final origins = <String, Map<String, dynamic>>{};
  final products = <String, Map<String, dynamic>>{};
  final categories = <String, Map<String, dynamic>>{};

  for (final sale in selected) {
    final date = _saleDate(sale);
    if (date == null) continue;
    final total = _asNum(sale['total']).toInt();
    final trendKey = bucket == 'hourly'
        ? date.hour.toString().padLeft(2, '0')
        : _localDay(date);
    final trendRow = trend.putIfAbsent(trendKey, () => {
      'bucket': trendKey,
      'total': 0,
      'tickets': 0,
    });
    trendRow['total'] = _asNum(trendRow['total']) + total;
    trendRow['tickets'] = _asNum(trendRow['tickets']) + 1;

    final hour = date.hour.toString().padLeft(2, '0');
    final hourRow = hours.putIfAbsent(hour, () => {'hora': hour, 'ventas': 0});
    hourRow['ventas'] = _asNum(hourRow['ventas']) + 1;
    final weekday = date.weekday % 7;
    final weekdayRow = weekdays.putIfAbsent(weekday, () => {
      'weekday': weekday,
      'tickets': 0,
      'total': 0,
    });
    weekdayRow['tickets'] = _asNum(weekdayRow['tickets']) + 1;
    weekdayRow['total'] = _asNum(weekdayRow['total']) + total;

    final method = sale['payment_method']?.toString() ?? 'Otro';
    final paymentRow = payments.putIfAbsent(method, () => {
      'method': method,
      'total': 0,
      'tickets': 0,
    });
    paymentRow['total'] = _asNum(paymentRow['total']) + total;
    paymentRow['tickets'] = _asNum(paymentRow['tickets']) + 1;

    final modality = sale['modality']?.toString() == 'DOMICILIO'
        ? 'DOMICILIO'
        : 'SIN_DOMICILIO';
    final deliveryRow = delivery.putIfAbsent(modality, () => {
      'modality': modality,
      'total': 0,
      'tickets': 0,
    });
    deliveryRow['total'] = _asNum(deliveryRow['total']) + total;
    deliveryRow['tickets'] = _asNum(deliveryRow['tickets']) + 1;

    final source = sale['source']?.toString() ?? 'LOCAL';
    final originRow = origins.putIfAbsent(source, () => {
      'source': source,
      'total': 0,
      'tickets': 0,
    });
    originRow['total'] = _asNum(originRow['total']) + total;
    originRow['tickets'] = _asNum(originRow['tickets']) + 1;

    for (final item in (sale['products'] as List? ?? const [])) {
      if (item is! Map) continue;
      final name = item['name']?.toString() ?? 'Producto';
      final quantity = _asNum(item['quantity']).toInt();
      final lineTotal = _asNum(item['price']).toInt() * quantity;
      final product = products.putIfAbsent(name, () => {
        'producto': name,
        'unidades': 0,
        'ventas': 0,
        'costo': 0,
      });
      product['unidades'] = _asNum(product['unidades']) + quantity;
      product['ventas'] = _asNum(product['ventas']) + lineTotal;
      product['costo'] = _asNum(product['costo']) +
          _asNum(item['cost_snapshot']) * quantity;

      final categoryName = item['category']?.toString().trim().isNotEmpty == true
          ? item['category'].toString()
          : 'Sin categoría';
      final category = categories.putIfAbsent(categoryName, () => {
        'category': categoryName,
        'units': 0,
        'total': 0,
      });
      category['units'] = _asNum(category['units']) + quantity;
      category['total'] = _asNum(category['total']) + lineTotal;
    }
  }

  report['sales_trend'] = trend.values.toList()
    ..sort((a, b) => a['bucket'].toString().compareTo(b['bucket'].toString()));
  report['peak_hours'] = hours.values.toList()
    ..sort((a, b) => _asNum(b['ventas']).compareTo(_asNum(a['ventas'])));
  report['peak_weekdays'] = weekdays.values.toList()
    ..sort((a, b) => _asNum(a['weekday']).compareTo(_asNum(b['weekday'])));
  report['payment_methods'] = payments.values.toList()
    ..sort((a, b) => _asNum(b['total']).compareTo(_asNum(a['total'])));
  report['delivery_modes'] = delivery.values.toList();
  report['sales_by_origin'] = origins.values.toList();
  report['products'] = products.values.toList()
    ..sort((a, b) => _asNum(b['unidades']).compareTo(_asNum(a['unidades'])));
  report['products_slowest'] = products.values.toList()
    ..sort((a, b) => _asNum(a['unidades']).compareTo(_asNum(b['unidades'])));
  report['categories'] = categories.values.toList()
    ..sort((a, b) => _asNum(b['units']).compareTo(_asNum(a['units'])));
}

Future<List<Map<String, dynamic>>> salesHistoryWithOfflineCache({
  required ApiClient api,
  required PosDatabase database,
}) async {
  final key = 'sales_history_${await api.userId ?? 'user'}';
  late List<Map<String, dynamic>> rows;
  try {
    rows = await api.salesHistory();
    await database.saveLocalJson(key, {
      'saved_at': DateTime.now().toUtc().toIso8601String(),
      'rows': rows,
    });
  } catch (_) {
    final cached = await database.readLocalJson(key);
    final snapshot = cached?['rows'];
    rows = snapshot is List
        ? snapshot.whereType<Map>().map((row) => {
            ...Map<String, dynamic>.from(row),
            '_offline': true,
          }).toList()
        : <Map<String, dynamic>>[];
  }
  final localEvents = await database.localSaleEvents(limit: 1000);
  final localRows = await _pendingSaleRows(database, localEvents);
  for (final localRow in localRows) {
    final uuid = localRow['_client_uuid']?.toString();
    final orderId = localRow['order_id']?.toString();
    final remoteIndex = rows.indexWhere((row) =>
        row['reference']?.toString() == uuid ||
        (orderId != null && row['order_id']?.toString() == orderId));
    if (remoteIndex < 0) {
      rows.add({...localRow, '_local_only': true});
    } else {
      final remote = rows[remoteIndex];
      final localProducts = localRow['products'] as List? ?? const [];
      rows[remoteIndex] = {
        ...localRow,
        ...remote,
        'products': localProducts.isNotEmpty
            ? localProducts
            : remote['products'] ?? const [],
        '_client_uuid': uuid,
        '_shift_id': localRow['_shift_id'],
        '_cost': localRow['_cost'],
        '_pending': localRow['_pending'],
        '_offline': localRow['_offline'],
        '_local_only': false,
      };
    }
  }
  final deletedReferences = await database.deletedSaleReferences();
  rows.removeWhere((row) => deletedReferences.contains(
        row['reference']?.toString() ?? row['_client_uuid']?.toString() ?? '',
      ));
  DateTime saleDate(Map<String, dynamic> row) =>
      _saleDate(row) ?? DateTime(1970);
  rows.sort((a, b) => saleDate(b).compareTo(saleDate(a)));
  return rows;
}

const green = Color(0xFF155F4B);
const orange = Color(0xFFE78A24);
const defaultDeliveryFee = 1000;

Map<String, dynamic> _eventPayload(SyncOutboxData event) {
  try {
    final value = jsonDecode(event.payloadJson);
    return value is Map<String, dynamic> ? value : <String, dynamic>{};
  } catch (_) {
    return <String, dynamic>{};
  }
}

num _asNum(Object? value) => num.tryParse(value?.toString() ?? '') ?? 0;

String _localDay(DateTime date) {
  final local = date.toLocal();
  return '${local.year.toString().padLeft(4, '0')}-${local.month.toString().padLeft(2, '0')}-${local.day.toString().padLeft(2, '0')}';
}

DateTime? _saleDate(Map<String, dynamic> sale) {
  final createdAt = sale['created_at']?.toString();
  if (createdAt != null && createdAt.isNotEmpty) {
    return DateTime.tryParse(createdAt)?.toLocal();
  }
  final soldAt = sale['sold_at']?.toString();
  if (soldAt == null || soldAt.isEmpty) return null;
  // SQLite timestamps from the Worker have no timezone suffix and are UTC.
  final hasTimezone = RegExp(r'(Z|[+-]\d{2}:?\d{2})$').hasMatch(soldAt);
  final normalized = soldAt.contains('T') ? soldAt : soldAt.replaceFirst(' ', 'T');
  return DateTime.tryParse(hasTimezone ? normalized : '${normalized}Z')?.toLocal();
}

String _saleDay(Map<String, dynamic> sale) {
  final date = _saleDate(sale);
  return date == null ? '' : _localDay(date);
}

void _reconcileDashboardIncome(
  Map<String, dynamic> dashboard,
  List<Map<String, dynamic>> history,
) {
  final today = _localDay(DateTime.now());
  final todaySales = history.where((sale) => _saleDay(sale) == today).toList();
  if (todaySales.isEmpty) return;

  var tickets = 0;
  var total = 0;
  var cash = 0;
  var transfer = 0;
  final origins = <String, Map<String, dynamic>>{};
  for (final sale in todaySales) {
    tickets++;
    final saleTotal = _asNum(sale['total']).toInt();
    total += saleTotal;
    cash += _asNum(sale['cash']).toInt();
    transfer += _asNum(sale['transfer']).toInt();
    final source = sale['source']?.toString() ?? 'LOCAL';
    final origin = origins.putIfAbsent(source, () => {
      'source': source,
      'total': 0,
      'tickets': 0,
    });
    origin['total'] = _asNum(origin['total']) + saleTotal;
    origin['tickets'] = _asNum(origin['tickets']) + 1;
  }
  dashboard['income'] = {
    'tickets': tickets,
    'total': total,
    'efectivo': cash,
    'transferencia': transfer,
  };
  dashboard['sales_by_origin'] = origins.values.toList();
}

void _reconcileReportIncome(
  Map<String, dynamic> report,
  List<Map<String, dynamic>> history,
  String start,
  String end,
) {
  final selected = history.where((sale) {
    final day = _saleDay(sale);
    return day.isNotEmpty && day.compareTo(start) >= 0 && day.compareTo(end) <= 0;
  }).toList();
  if (selected.isEmpty) return;

  final summary = Map<String, dynamic>.from(
    (report['summary'] as Map?)?.cast<String, dynamic>() ?? const {},
  );
  var cash = 0;
  var transfer = 0;
  var total = 0;
  final origins = <String, Map<String, dynamic>>{};
  for (final sale in selected) {
    final saleTotal = _asNum(sale['total']).toInt();
    total += saleTotal;
    cash += _asNum(sale['cash']).toInt();
    transfer += _asNum(sale['transfer']).toInt();
    final source = sale['source']?.toString() ?? 'LOCAL';
    final origin = origins.putIfAbsent(source, () => {
      'source': source,
      'total': 0,
      'tickets': 0,
    });
    origin['total'] = _asNum(origin['total']) + saleTotal;
    origin['tickets'] = _asNum(origin['tickets']) + 1;
  }
  summary['tickets'] = selected.length;
  summary['ingresos'] = total;
  summary['efectivo'] = cash;
  summary['transferencia'] = transfer;
  summary['ticket_promedio'] = total / selected.length;
  summary['utilidad_bruta'] = total - _asNum(summary['costo']);
  summary['utilidad_neta'] = total -
      _asNum(summary['costo']) -
      _asNum(summary['gastos']);
  report['summary'] = summary;
  report['sales_by_origin'] = origins.values.toList();
}

Future<List<Map<String, dynamic>>> _pendingSaleRows(
  PosDatabase database,
  List<SyncOutboxData> events,
) async {
  final rows = <Map<String, dynamic>>[];
  for (final event in events) {
    final payload = _eventPayload(event);
    final pending = event.syncedAt == null;
    if (event.eventType == 'sale') {
      final items = (payload['items'] as List? ?? const [])
          .whereType<Map>()
          .map((item) => {
            'productId': item['product_id']?.toString() ?? '',
            'name': item['name']?.toString() ?? 'Producto',
            'category': item['category']?.toString() ?? '',
            'quantity': _asNum(item['quantity']).toInt(),
            'price': _asNum(item['price']).toInt(),
            'cost_snapshot': _asNum(item['cost_snapshot']),
            'modifiers': item['modifiers'] ?? const [],
            'notes': item['notes']?.toString() ?? '',
          })
          .toList();
      final cashValue = _asNum(payload['cash']).toInt();
      final transferValue = _asNum(payload['transfer']).toInt();
      final cost = (payload['items'] as List? ?? const []).whereType<Map>().fold<num>(
        0,
        (sum, item) => sum + _asNum(item['cost_snapshot']) * _asNum(item['quantity']),
      );
      final modality = payload['modality']?.toString() ?? 'LOCAL';
      rows.add({
        'type': 'VENTA',
        'reference': event.clientUuid,
        'customer_name': payload['customer']?.toString().isNotEmpty == true
            ? payload['customer'].toString()
            : 'Cliente local',
        'phone': '',
        'source': payload['source']?.toString() == 'WHATSAPP'
            ? 'WHATSAPP'
            : 'LOCAL',
        'modality': modality,
        'address': payload['address']?.toString() ?? '',
        'delivery_fee': _asNum(payload['delivery_fee']).toInt(),
        'total': cashValue + transferValue,
        'cash': cashValue,
        'transfer': transferValue,
        'cost': cost,
        '_cost': cost,
        'payment_method': cashValue > 0 && transferValue > 0
            ? 'Mixto'
            : cashValue > 0
            ? 'Efectivo'
            : 'Transferencia',
        'products': items,
        'created_at': event.createdAt.toIso8601String(),
        'sold_at': event.createdAt.toLocal().toString(),
        'status': pending ? 'PENDIENTE DE SINCRONIZAR' : 'ENTREGADO',
        '_offline': pending,
        '_client_uuid': event.clientUuid,
        '_shift_id': payload['shift_id']?.toString(),
        '_pending': pending,
      });
    } else if (event.eventType == 'manual_sale') {
      final amount = _asNum(payload['amount']).toInt();
      final cashValue = _asNum(payload['cash']).toInt();
      final transferValue = _asNum(payload['transfer']).toInt();
      rows.add({
        'type': 'VENTA',
        'reference': event.clientUuid,
        'customer_name': 'Venta manual',
        'phone': '',
        'source': payload['source']?.toString() == 'WHATSAPP'
            ? 'WHATSAPP'
            : 'LOCAL',
        'modality': payload['modality']?.toString() ?? 'LOCAL',
        'address': '',
        'delivery_fee': 0,
        'total': amount,
        'cash': cashValue,
        'transfer': transferValue,
        'cost': 0,
        '_cost': 0,
        'payment_method': cashValue > 0 && transferValue > 0
            ? 'Mixto'
            : cashValue > 0
            ? 'Efectivo'
            : 'Transferencia',
        'products': const [],
        'created_at': event.createdAt.toIso8601String(),
        'sold_at': event.createdAt.toLocal().toString(),
        'status': pending ? 'PENDIENTE DE SINCRONIZAR' : 'ENTREGADO',
        '_offline': pending,
        '_client_uuid': event.clientUuid,
        '_shift_id': payload['shift_id']?.toString(),
        '_pending': pending,
      });
    } else if (event.eventType == 'local_delivered' ||
        event.eventType == 'whatsapp_delivered') {
      final orderId = int.tryParse(payload['order_id']?.toString() ?? '');
      final order = orderId == null ? null : await database.cachedOrder(orderId);
      if (order == null) continue;
      final cashValue = event.eventType == 'local_delivered'
          ? _asNum(payload['cash']).toInt()
          : order.paymentMethod == 'Transferencia'
          ? 0
          : order.total;
      final transferValue = event.eventType == 'local_delivered'
          ? _asNum(payload['transfer']).toInt()
          : order.total - cashValue;
      rows.add({
        'type': 'VENTA',
        'order_id': order.orderId,
        'reference': event.clientUuid,
        'customer_name': order.customerName,
        'phone': order.phone,
        'source': order.source,
        'modality': order.address.isNotEmpty ? 'DOMICILIO' : 'LOCAL',
        'address': order.address,
        'delivery_fee': 0,
        'total': order.total,
        'cash': cashValue,
        'transfer': transferValue,
        'cost': 0,
        '_cost': 0,
        'payment_method': cashValue > 0 && transferValue > 0
            ? 'Mixto'
            : cashValue > 0
            ? 'Efectivo'
            : 'Transferencia',
        'products': jsonDecode(order.productsJson),
        'created_at': event.createdAt.toIso8601String(),
        'sold_at': event.createdAt.toLocal().toString(),
        'status': pending ? 'PENDIENTE DE SINCRONIZAR' : 'ENTREGADO',
        '_offline': pending,
        '_client_uuid': event.clientUuid,
        '_shift_id': payload['shift_id']?.toString(),
        '_pending': pending,
      });
    }
  }
  final deletedReferences = await database.deletedSaleReferences();
  rows.removeWhere((row) => deletedReferences.contains(
        row['reference']?.toString() ?? row['_client_uuid']?.toString() ?? '',
      ));
  return rows;
}

Map<String, dynamic> _applyPendingDashboard(
  Map<String, dynamic> original,
  List<SyncOutboxData> events,
  List<Map<String, dynamic>> sales,
  LocalShift? localShift,
) {
  final data = Map<String, dynamic>.from(original);
  if (localShift != null) {
    data['open_shift'] = {
      'id': localShift.shiftId,
      'owner_id': localShift.userId,
      'base_inicial': localShift.openingCash,
      'abierto_en': localShift.openedAt.toIso8601String(),
    };
  } else {
    final open = data['open_shift'];
    final closedLocally = events.any((event) {
      if (event.eventType != 'shift_close') return false;
      return _eventPayload(event)['shift_id']?.toString() ==
          (open is Map ? open['id']?.toString() : null);
    });
    if (closedLocally) {
      data['open_shift'] = null;
      data['cash_summary'] = null;
    }
  }

  final today = _localDay(DateTime.now());
  final todaySales = sales.where((sale) =>
      _localDay(DateTime.tryParse(sale['created_at']?.toString() ?? '') ?? DateTime(1970)) == today);
  final income = Map<String, dynamic>.from(
    (data['income'] as Map?)?.cast<String, dynamic>() ?? const {},
  );
  final byOrigin = <String, Map<String, dynamic>>{};
  for (final value in (data['sales_by_origin'] as List? ?? const [])) {
    if (value is Map) {
      final row = Map<String, dynamic>.from(value);
      byOrigin[row['source']?.toString() ?? 'LOCAL'] = row;
    }
  }
  var tickets = 0;
  var total = 0;
  var cashTotal = 0;
  var transferTotal = 0;
  for (final sale in todaySales) {
    tickets++;
    total += _asNum(sale['total']).toInt();
    cashTotal += _asNum(sale['cash']).toInt();
    transferTotal += _asNum(sale['transfer']).toInt();
    final source = sale['source']?.toString() ?? 'LOCAL';
    final row = byOrigin.putIfAbsent(source, () => {
      'source': source,
      'total': 0,
      'tickets': 0,
    });
    row['total'] = _asNum(row['total']) + _asNum(sale['total']);
    row['tickets'] = _asNum(row['tickets']) + 1;
  }
  if (tickets > 0) {
    income['tickets'] = _asNum(income['tickets']) + tickets;
    income['total'] = _asNum(income['total']) + total;
    income['efectivo'] = _asNum(income['efectivo']) + cashTotal;
    income['transferencia'] = _asNum(income['transferencia']) + transferTotal;
    data['income'] = income;
    data['sales_by_origin'] = byOrigin.values.toList();
  }

  final openShift = data['open_shift'];
  final shiftId = openShift is Map ? openShift['id']?.toString() : null;
  if (shiftId != null) {
    final base = Map<String, dynamic>.from(
      (data['cash_summary'] as Map?)?.cast<String, dynamic>() ?? const {},
    );
    base['base_inicial'] = _asNum(base['base_inicial']).toInt() == 0 && localShift != null
        ? localShift.openingCash
        : _asNum(base['base_inicial']);
    var cashSales = 0;
    var transferSales = 0;
    var cashExpenses = 0;
    var transferExpenses = 0;
    var additions = 0;
    for (final sale in sales.where((row) => row['_shift_id']?.toString() == shiftId)) {
      cashSales += _asNum(sale['cash']).toInt();
      transferSales += _asNum(sale['transfer']).toInt();
    }
    for (final event in events) {
      final payload = _eventPayload(event);
      if (payload['shift_id']?.toString() != shiftId) continue;
      if (event.eventType == 'cash_movement') {
        final amount = _asNum(payload['amount']).toInt();
        final method = payload['payment_method']?.toString() ?? 'Efectivo';
        if (payload['movement_type'] == 'APORTE_BASE') {
          additions += amount;
        } else if (payload['movement_type'] == 'GASTO') {
          if (method == 'Transferencia') {
            transferExpenses += amount;
          } else {
            cashExpenses += amount;
          }
        }
      } else if (event.eventType == 'inventory_purchase' &&
          payload['register_cash'] == true) {
        final amount = _asNum(payload['total_cost']).toInt();
        if (payload['payment_method'] == 'Transferencia') {
          transferExpenses += amount;
        } else {
          cashExpenses += amount;
        }
      }
    }
    base['ventas_efectivo'] = _asNum(base['ventas_efectivo']) + cashSales;
    base['ventas_transferencia'] =
        _asNum(base['ventas_transferencia']) + transferSales;
    base['gastos_efectivo'] = _asNum(base['gastos_efectivo']) + cashExpenses;
    base['gastos_transferencia'] =
        _asNum(base['gastos_transferencia']) + transferExpenses;
    base['aportes_base'] = _asNum(base['aportes_base']) + additions;
    base['efectivo_esperado'] = _asNum(base['base_inicial']) +
        _asNum(base['ventas_efectivo']) -
        _asNum(base['gastos_efectivo']) +
        _asNum(base['aportes_base']);
    base['transferencia_neta'] = _asNum(base['ventas_transferencia']) -
        _asNum(base['gastos_transferencia']);
    data['cash_summary'] = base;
  }
  return data;
}

Map<String, dynamic> _applyPendingReport(
  Map<String, dynamic> original,
  List<SyncOutboxData> events,
  List<Map<String, dynamic>> sales,
  String start,
  String end,
  String bucket,
) {
  final report = Map<String, dynamic>.from(original);
  final summary = Map<String, dynamic>.from(
    (report['summary'] as Map?)?.cast<String, dynamic>() ?? const {},
  );
  final selectedSales = sales.where((sale) {
    final date = _localDay(
      DateTime.tryParse(sale['created_at']?.toString() ?? '') ?? DateTime(1970),
    );
    return date.compareTo(start) >= 0 && date.compareTo(end) <= 0;
  }).toList();
  var pendingIncome = 0;
  var pendingCash = 0;
  var pendingTransfer = 0;
  var pendingCost = 0;
  final products = <String, Map<String, dynamic>>{};
  final origins = <String, Map<String, dynamic>>{};
  final hours = <String, Map<String, dynamic>>{};
  Map<String, Map<String, dynamic>> indexedRows(String field, String key) => {
    for (final value in (report[field] as List? ?? const []))
      if (value is Map)
        (value[key]?.toString() ?? ''): Map<String, dynamic>.from(value),
  };
  final trend = indexedRows('sales_trend', 'bucket');
  final payments = indexedRows('payment_methods', 'method');
  final modalities = indexedRows('delivery_modes', 'modality');
  final weekdays = indexedRows('peak_weekdays', 'weekday');
  final categories = indexedRows('categories', 'category');
  final slowProducts = indexedRows('products_slowest', 'product');
  final expenseMethods = indexedRows('expenses_by_payment', 'method');
  final purchaseSummary = Map<String, dynamic>.from(
    (report['inventory_purchases'] as Map?)?.cast<String, dynamic>() ??
        const {},
  );

  String trendKey(DateTime date) {
    final local = date.toLocal();
    if (bucket == 'hourly') {
      return local.hour.toString().padLeft(2, '0');
    }
    if (bucket == 'monthly') {
      return '${local.year.toString().padLeft(4, '0')}-${local.month.toString().padLeft(2, '0')}';
    }
    if (bucket == 'weekly') {
      final yearStart = DateTime(local.year, 1, 1);
      final firstMonday = yearStart.add(
        Duration(days: (8 - yearStart.weekday) % 7),
      );
      final week = local.isBefore(firstMonday)
          ? 0
          : local.difference(firstMonday).inDays ~/ 7 + 1;
      return '${local.year}-W${week.toString().padLeft(2, '0')}';
    }
    return _localDay(local);
  }

  Map<String, dynamic> ensure(
    Map<String, Map<String, dynamic>> rows,
    String key,
    Map<String, Object?> values,
  ) => rows.putIfAbsent(key, () => values);

  for (final value in (report['products'] as List? ?? const [])) {
    if (value is Map) {
      final row = Map<String, dynamic>.from(value);
      products[row['producto']?.toString() ?? 'Producto'] = row;
    }
  }
  for (final value in (report['sales_by_origin'] as List? ?? const [])) {
    if (value is Map) {
      final row = Map<String, dynamic>.from(value);
      origins[row['source']?.toString() ?? 'LOCAL'] = row;
    }
  }
  for (final value in (report['peak_hours'] as List? ?? const [])) {
    if (value is Map) {
      final row = Map<String, dynamic>.from(value);
      hours[row['hora']?.toString() ?? '00'] = row;
    }
  }
  for (final sale in selectedSales) {
    final total = _asNum(sale['total']).toInt();
    final cashValue = _asNum(sale['cash']).toInt();
    final transferValue = _asNum(sale['transfer']).toInt();
    pendingIncome += total;
    pendingCash += cashValue;
    pendingTransfer += transferValue;
    pendingCost += _asNum(sale['_cost']).toInt();
    final created = DateTime.tryParse(sale['created_at']?.toString() ?? '') ??
        DateTime.now();
    final key = trendKey(created);
    final trendRow = ensure(trend, key, {
      'bucket': key,
      'total': 0,
      'tickets': 0,
    });
    trendRow['total'] = _asNum(trendRow['total']) + total;
    trendRow['tickets'] = _asNum(trendRow['tickets']) + 1;
    final method = sale['payment_method']?.toString() ?? 'Otro';
    final paymentRow = ensure(payments, method, {
      'method': method,
      'total': 0,
      'tickets': 0,
    });
    paymentRow['total'] = _asNum(paymentRow['total']) + total;
    paymentRow['tickets'] = _asNum(paymentRow['tickets']) + 1;
    final modality = sale['modality']?.toString() == 'DOMICILIO'
        ? 'DOMICILIO'
        : 'SIN_DOMICILIO';
    final modalityRow = ensure(modalities, modality, {
      'modality': modality,
      'total': 0,
      'tickets': 0,
    });
    modalityRow['total'] = _asNum(modalityRow['total']) + total;
    modalityRow['tickets'] = _asNum(modalityRow['tickets']) + 1;
    final weekday = created.toLocal().weekday % 7;
    final weekdayRow = ensure(weekdays, '$weekday', {
      'weekday': weekday,
      'tickets': 0,
      'total': 0,
    });
    weekdayRow['tickets'] = _asNum(weekdayRow['tickets']) + 1;
    weekdayRow['total'] = _asNum(weekdayRow['total']) + total;
    final source = sale['source']?.toString() ?? 'LOCAL';
    final origin = origins.putIfAbsent(source, () => {
      'source': source,
      'total': 0,
      'tickets': 0,
    });
    origin['total'] = _asNum(origin['total']) + total;
    origin['tickets'] = _asNum(origin['tickets']) + 1;
    final hour = created.toLocal().hour.toString().padLeft(2, '0');
    final row = hours.putIfAbsent(hour, () => {'hora': hour, 'ventas': 0});
    row['ventas'] = _asNum(row['ventas']) + 1;
    for (final value in (sale['products'] as List? ?? const [])) {
      if (value is! Map) continue;
      final name = value['name']?.toString() ?? 'Producto';
      final quantity = _asNum(value['quantity']).toInt();
      final lineSales = _asNum(value['price']).toInt() * quantity;
      final lineCost = _asNum(value['cost_snapshot']) * quantity;
      final product = products.putIfAbsent(name, () => {
        'producto': name,
        'unidades': 0,
        'ventas': 0,
        'costo': 0,
      });
      product['unidades'] = _asNum(product['unidades']) + quantity;
      product['ventas'] = _asNum(product['ventas']) + lineSales;
      product['costo'] = _asNum(product['costo']) + lineCost;
      final categoryName = value['category']?.toString().trim().isNotEmpty == true
          ? value['category'].toString()
          : 'Sin categoría';
      final category = ensure(categories, categoryName, {
        'category': categoryName,
        'units': 0,
        'total': 0,
      });
      category['units'] = _asNum(category['units']) + quantity;
      category['total'] = _asNum(category['total']) + lineSales;
      final slowProduct = ensure(slowProducts, name, {
        'product': name,
        'category': categoryName,
        'units': 0,
      });
      slowProduct['units'] = _asNum(slowProduct['units']) + quantity;
    }
  }
  var pendingExpenses = 0;
  for (final event in events) {
    final date = _localDay(event.createdAt);
    final payload = _eventPayload(event);
    if (date.compareTo(start) < 0 || date.compareTo(end) > 0) continue;
    if (event.eventType == 'cash_movement' &&
        payload['movement_type'] == 'GASTO') {
      pendingExpenses += _asNum(payload['amount']).toInt();
      final method = payload['payment_method']?.toString() ?? 'Efectivo';
      final row = ensure(expenseMethods, method, {
        'method': method,
        'total': 0,
        'movements': 0,
      });
      row['total'] = _asNum(row['total']) + _asNum(payload['amount']);
      row['movements'] = _asNum(row['movements']) + 1;
    } else if (event.eventType == 'inventory_purchase') {
      purchaseSummary['total'] = _asNum(purchaseSummary['total']) +
          _asNum(payload['total_cost']);
      purchaseSummary['movements'] = _asNum(purchaseSummary['movements']) + 1;
    }
  }
  final tickets = _asNum(summary['tickets']) + selectedSales.length;
  final income = _asNum(summary['ingresos']) + pendingIncome;
  final cost = _asNum(summary['costo']) + pendingCost;
  final expenses = _asNum(summary['gastos']) + pendingExpenses;
  summary['tickets'] = tickets;
  summary['ingresos'] = income;
  summary['efectivo'] = _asNum(summary['efectivo']) + pendingCash;
  summary['transferencia'] = _asNum(summary['transferencia']) + pendingTransfer;
  summary['costo'] = cost;
  summary['gastos'] = expenses;
  summary['ticket_promedio'] = tickets == 0 ? 0 : income / tickets;
  summary['utilidad_bruta'] = income - cost;
  summary['utilidad_neta'] = income - cost - expenses;
  report['summary'] = summary;
  report['_pending_count'] = selectedSales.length + events.where((event) {
    final date = _localDay(event.createdAt);
    final payload = _eventPayload(event);
    return ((event.eventType == 'cash_movement' &&
                payload['movement_type'] == 'GASTO') ||
            event.eventType == 'inventory_purchase') &&
        date.compareTo(start) >= 0 &&
        date.compareTo(end) <= 0;
  }).length;
  report['products'] = products.values.toList()
    ..sort((a, b) => _asNum(b['unidades']).compareTo(_asNum(a['unidades'])));
  report['sales_by_origin'] = origins.values.toList();
  report['peak_hours'] = hours.values.toList()
    ..sort((a, b) => _asNum(b['ventas']).compareTo(_asNum(a['ventas'])));
  report['sales_trend'] = trend.values.toList()
    ..sort((a, b) => a['bucket'].toString().compareTo(b['bucket'].toString()));
  report['payment_methods'] = payments.values.toList()
    ..sort((a, b) => _asNum(b['total']).compareTo(_asNum(a['total'])));
  report['delivery_modes'] = modalities.values.toList();
  report['peak_weekdays'] = weekdays.values.toList()
    ..sort((a, b) => _asNum(a['weekday']).compareTo(_asNum(b['weekday'])));
  report['categories'] = categories.values.toList()
    ..sort((a, b) => _asNum(b['units']).compareTo(_asNum(a['units'])));
  report['products_slowest'] = slowProducts.values.toList()
    ..sort((a, b) => _asNum(a['units']).compareTo(_asNum(b['units'])));
  report['expenses_by_payment'] = expenseMethods.values.toList();
  report['inventory_purchases'] = purchaseSummary;
  return report;
}

void showActionMessage(
  BuildContext context,
  String message, {
  bool error = false,
}) {
  if (!context.mounted) return;
  final overlay = Overlay.maybeOf(context, rootOverlay: true);
  if (overlay == null) return;
  late final OverlayEntry entry;
  entry = OverlayEntry(
    builder: (_) => Positioned(
      top: 12,
      right: 12,
      child: SafeArea(
        child: Align(
          alignment: Alignment.topRight,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 360),
            child: Material(
              color: error ? const Color(0xFFB42318) : green,
              elevation: 8,
              borderRadius: BorderRadius.circular(14),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
                child: Row(
                  children: [
                    Icon(
                      error ? Icons.error_outline : Icons.check_circle_outline,
                      color: Colors.white,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        message,
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      onPressed: () => entry.remove(),
                      icon: const Icon(Icons.close, color: Colors.white),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  overlay.insert(entry);
  Future<void>.delayed(const Duration(seconds: 4), () {
    if (entry.mounted) entry.remove();
  });
}

Future<String?> textInputDialog(
  BuildContext context, {
  required String title,
  String? label,
  String? hint,
  TextInputType keyboardType = TextInputType.text,
  String actionLabel = 'Guardar',
}) => showDialog<String>(
  context: context,
  builder: (_) => TextInputDialog(
    title: title,
    label: label,
    hint: hint,
    keyboardType: keyboardType,
    actionLabel: actionLabel,
  ),
);

class TextInputDialog extends StatefulWidget {
  const TextInputDialog({
    super.key,
    required this.title,
    this.label,
    this.hint,
    this.keyboardType = TextInputType.text,
    this.actionLabel = 'Guardar',
  });

  final String title;
  final String? label;
  final String? hint;
  final TextInputType keyboardType;
  final String actionLabel;

  @override
  State<TextInputDialog> createState() => _TextInputDialogState();
}

class _TextInputDialogState extends State<TextInputDialog> {
  final controller = TextEditingController();

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: TextField(
      controller: controller,
      keyboardType: widget.keyboardType,
      decoration: InputDecoration(
        labelText: widget.label,
        hintText: widget.hint,
        border: const OutlineInputBorder(),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancelar'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, controller.text.trim()),
        child: Text(widget.actionLabel),
      ),
    ],
  );
}

class EntryField {
  const EntryField(
    this.key,
    this.label, {
    this.initialValue = '',
    this.keyboardType = TextInputType.text,
    this.obscureText = false,
  });

  final String key;
  final String label;
  final String initialValue;
  final TextInputType keyboardType;
  final bool obscureText;
}

class EntryDialog extends StatefulWidget {
  const EntryDialog({
    super.key,
    required this.title,
    required this.fields,
    required this.actionLabel,
    this.choiceKey,
    this.choiceLabel,
    this.choices = const [],
    this.initialChoice,
  });

  final String title;
  final List<EntryField> fields;
  final String actionLabel;
  final String? choiceKey;
  final String? choiceLabel;
  final List<String> choices;
  final String? initialChoice;

  @override
  State<EntryDialog> createState() => _EntryDialogState();
}

class _EntryDialogState extends State<EntryDialog> {
  late final Map<String, TextEditingController> controllers = {
    for (final field in widget.fields)
      field.key: TextEditingController(text: field.initialValue),
  };
  late String? choice = widget.initialChoice;

  @override
  void dispose() {
    for (final controller in controllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  void save() {
    final values = <String, Object?>{
      for (final field in widget.fields)
        field.key: controllers[field.key]!.text.trim(),
      if (widget.choiceKey != null) widget.choiceKey!: choice,
    };
    Navigator.pop(context, values);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final field in widget.fields) ...[
            TextField(
              controller: controllers[field.key],
              keyboardType: field.keyboardType,
              obscureText: field.obscureText,
              decoration: InputDecoration(
                labelText: field.label,
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 10),
          ],
          if (widget.choiceKey != null)
            DropdownButtonFormField<String>(
              value: choice,
              decoration: InputDecoration(
                labelText: widget.choiceLabel,
                border: const OutlineInputBorder(),
              ),
              items: widget.choices
                  .map(
                    (item) => DropdownMenuItem(value: item, child: Text(item)),
                  )
                  .toList(),
              onChanged: (value) => setState(() => choice = value),
            ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancelar'),
      ),
      FilledButton(onPressed: save, child: Text(widget.actionLabel)),
    ],
  );
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(PosApp(database: PosDatabase(), api: ApiClient()));
}

class PosApp extends StatelessWidget {
  const PosApp({super.key, required this.database, required this.api});
  final PosDatabase database;
  final ApiClient api;
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'La Salvajada POS',
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
      useMaterial3: true,
      colorScheme: ColorScheme.fromSeed(seedColor: green, primary: green),
      scaffoldBackgroundColor: const Color(0xFFF7F4EF),
      cardTheme: CardThemeData(
        color: Colors.white,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: Color(0xFFEAE3D8)),
        ),
      ),
    ),
    home: Gate(database: database, api: api),
  );
}

class Gate extends StatefulWidget {
  const Gate({super.key, required this.database, required this.api});
  final PosDatabase database;
  final ApiClient api;
  @override
  State<Gate> createState() => _GateState();
}

class _GateState extends State<Gate> {
  bool? signedIn;

  Future<void> logout() async {
    await widget.api.logout();
    if (mounted) setState(() => signedIn = false);
  }

  @override
  void initState() {
    super.initState();
    widget.api.setSessionExpiredHandler(logout);
    widget.api.token.then((value) {
      if (mounted) setState(() => signedIn = value != null);
    });
  }

  @override
  Widget build(BuildContext context) {
    if (signedIn == null)
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    return signedIn!
        ? Shell(
            database: widget.database,
            api: widget.api,
            onLogout: logout,
          )
        : Login(
            database: widget.database,
            api: widget.api,
            onLogin: () => setState(() => signedIn = true),
          );
  }
}

class Login extends StatefulWidget {
  const Login({
    super.key,
    required this.database,
    required this.api,
    required this.onLogin,
  });
  final PosDatabase database;
  final ApiClient api;
  final VoidCallback onLogin;
  @override
  State<Login> createState() => _LoginState();
}

class _LoginState extends State<Login> {
  final name = TextEditingController(text: 'admin');
  final pin = TextEditingController();
  bool busy = false;
  String? error;
  Future<void> submit() async {
    setState(() => busy = true);
    error = null;
    try {
      late final Map<String, dynamic> user;
      try {
        user = await widget.api.login(name.text, pin.text);
      } on NetworkUnavailableException {
        user = await widget.api.loginOffline(name.text, pin.text);
      }
      await widget.database
          .into(widget.database.localSettings)
          .insertOnConflictUpdate(
            LocalSettingsCompanion.insert(
              key: 'user_id',
              value: user['user_id'].toString(),
            ),
          );
      if (user['offline'] == true && mounted) {
        showActionMessage(
          context,
          'Acceso local. Las operaciones se sincronizarán al volver la conexión.',
        );
      }
      widget.onLogin();
    } catch (e) {
      setState(() => error = e.toString());
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  void dispose() {
    name.dispose();
    pin.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(22),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Card(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Center(
                      child: Image.asset(
                        'assets/logo.png',
                        height: 145,
                        fit: BoxFit.contain,
                      ),
                    ),
                    const SizedBox(height: 14),
                    Text(
                      'Punto de venta',
                      style: Theme.of(context).textTheme.headlineSmall
                          ?.copyWith(fontWeight: FontWeight.w800),
                    ),
                    const Text('Ventas, caja e inventario desde el celular.'),
                    const SizedBox(height: 22),
                    TextField(
                      controller: name,
                      decoration: const InputDecoration(
                        labelText: 'Usuario',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: pin,
                      obscureText: true,
                      onSubmitted: (_) => submit(),
                      decoration: const InputDecoration(
                        labelText: 'Contraseña o PIN',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    if (error != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 10),
                        child: Text(
                          error!,
                          style: const TextStyle(color: Colors.red),
                        ),
                      ),
                    const SizedBox(height: 16),
                    FilledButton(
                      onPressed: busy ? null : submit,
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Text(busy ? 'Ingresando…' : 'Ingresar'),
                      ),
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'Para entrar sin internet, este usuario debe iniciar sesión en línea una vez en este dispositivo.',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 12, color: Colors.black54),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

class Shell extends StatefulWidget {
  const Shell({
    super.key,
    required this.database,
    required this.api,
    required this.onLogout,
  });
  final PosDatabase database;
  final ApiClient api;
  final VoidCallback onLogout;
  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  late final SyncCoordinator sync = SyncCoordinator(widget.api, widget.database)
    ..start();
  late Future<Map<String, dynamic>> dashboardFuture;
  Map<String, dynamic>? dashboardSnapshot;
  int index = 0;
  String role = 'CAJERO';
  bool online = false;
  String? refreshError;
  @override
  void initState() {
    super.initState();
    dashboardFuture = dashboardWithOfflineCache(widget.api, widget.database);
    _rememberDashboard(dashboardFuture);
    widget.api.role.then((v) {
      if (!mounted) return;
      setState(() => role = v ?? 'CAJERO');
      refresh();
    });
    refresh();
  }

  void _rememberDashboard(Future<Map<String, dynamic>> future) {
    unawaited(future.then((value) {
      if (!mounted || !identical(dashboardFuture, future)) return;
      dashboardSnapshot = value;
      setState(() {});
    }).catchError((Object _) {}));
  }

  void _reloadDashboard() {
    final future = dashboardWithOfflineCache(widget.api, widget.database);
    setState(() {
      dashboardFuture = future;
    });
    _rememberDashboard(future);
  }

  Future<void> refresh() async {
    try {
      await widget.api.dashboard();
      if (mounted) {
        setState(() {
          online = true;
          refreshError = null;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          online = false;
          refreshError = error.toString();
        });
        _reloadDashboard();
      }
      return;
    }

    var section = 'sincronización de operaciones';
    try {
      await sync.syncNow();
      section = 'caja compartida';
      final dashboard = await widget.api.dashboard();
      await widget.database.saveLocalJson('dashboard_${role}', {
        'saved_at': DateTime.now().toUtc().toIso8601String(),
        'data': dashboard,
      });
      await widget.database.cacheSharedShift(
        dashboard['open_shift'] as Map<String, dynamic>?,
      );
      section = 'catálogo';
      await widget.database.cacheCatalog(await widget.api.catalog());
      section = 'inventario';
      await widget.database.cacheIngredients(await widget.api.inventory());
      if (role == 'ADMIN') {
        section = 'reportes';
        final now = DateTime.now();
        final first = now.subtract(const Duration(days: 6));
        String date(DateTime value) =>
            '${value.year.toString().padLeft(4, '0')}-${value.month.toString().padLeft(2, '0')}-${value.day.toString().padLeft(2, '0')}';
        final report = await widget.api.reports(
          start: date(first),
          end: date(now),
        );
        await widget.database.saveLocalJson(
          'report_${await widget.api.userId ?? 'user'}_${date(first)}_${date(now)}',
          {
            'saved_at': DateTime.now().toUtc().toIso8601String(),
            'data': report,
          },
        );
      }
      section = 'historial de ventas';
      final history = await widget.api.salesHistory();
      await widget.database.saveLocalJson(
        'sales_history_${await widget.api.userId ?? 'user'}',
        {
          'saved_at': DateTime.now().toUtc().toIso8601String(),
          'rows': history,
        },
      );
      if (role == 'ADMIN') {
        section = 'pedidos';
        await widget.database.saveOrders(await widget.api.orders());
      }
      if (mounted) {
        setState(() => refreshError = null);
        _reloadDashboard();
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          online = true;
          refreshError =
              'Worker conectado; no se pudo actualizar $section: $error';
        });
        _reloadDashboard();
      }
    }
  }

  @override
  void dispose() {
    sync.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pages = <Widget>[
      Home(
        database: widget.database,
        api: widget.api,
        sync: sync,
        role: role,
        online: online,
        refreshError: refreshError,
        onRefresh: refresh,
        dashboardFuture: dashboardFuture,
        dashboardSnapshot: dashboardSnapshot,
      ),
      Reports(api: widget.api, database: widget.database, sync: sync, role: role),
      Cash(
        database: widget.database,
        api: widget.api,
        sync: sync,
        role: role,
        isActive: index == 2,
      ),
      More(
        database: widget.database,
        api: widget.api,
        sync: sync,
        role: role,
        onRefresh: refresh,
        onLogout: widget.onLogout,
      ),
    ];
    return Scaffold(
      // Render only the selected tab. Keeping four nested Scaffolds mounted in
      // an IndexedStack was leaving the selected page blank on some emulator
      // builds after offstage pages completed asynchronous updates.
      body: pages[index],
      bottomNavigationBar: NavigationBar(
        selectedIndex: index,
        onDestinationSelected: (i) {
          setState(() => index = i);
          unawaited(sync.syncNow().then((_) {
            if (i == 0 && mounted) _reloadDashboard();
          }).catchError((Object _) {
            if (i == 0 && mounted) _reloadDashboard();
          }));
        },
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.space_dashboard_outlined),
            selectedIcon: Icon(Icons.space_dashboard),
            label: 'Inicio',
          ),
          NavigationDestination(
            icon: Icon(Icons.analytics_outlined),
            selectedIcon: Icon(Icons.analytics),
            label: 'Ventas',
          ),
          NavigationDestination(
            icon: Icon(Icons.point_of_sale_outlined),
            selectedIcon: Icon(Icons.point_of_sale),
            label: 'Caja',
          ),
          NavigationDestination(icon: Icon(Icons.more_horiz), label: 'Más'),
        ],
      ),
    );
  }
}

class Home extends StatelessWidget {
  const Home({
    super.key,
    required this.database,
    required this.api,
    required this.sync,
    required this.role,
    required this.online,
    required this.refreshError,
    required this.onRefresh,
    required this.dashboardFuture,
    required this.dashboardSnapshot,
  });
  final PosDatabase database;
  final ApiClient api;
  final SyncCoordinator sync;
  final String role;
  final bool online;
  final String? refreshError;
  final Future<void> Function() onRefresh;
  final Future<Map<String, dynamic>> dashboardFuture;
  final Map<String, dynamic>? dashboardSnapshot;
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Row(
        children: [
          Image.asset('assets/logo.png', width: 34, height: 34),
          const SizedBox(width: 8),
          const Text('La Salvajada'),
        ],
      ),
      actions: [
        Padding(
          padding: const EdgeInsets.only(right: 12),
          child: Chip(
            avatar: Icon(
              online ? Icons.cloud_done : Icons.cloud_off,
              size: 16,
              color: online ? green : orange,
            ),
            label: Text(online ? 'En línea' : 'Offline'),
          ),
        ),
      ],
    ),
    body: RefreshIndicator(
      onRefresh: onRefresh,
      child: ListView(
        padding: const EdgeInsets.all(14),
        children: [
          if (refreshError != null)
            Card(
              color: const Color(0xFFFFF1E8),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Text(refreshError!),
              ),
            ),
          Text(
            role == 'ADMIN' ? 'Resumen de hoy' : 'Registro de ventas',
            style: Theme.of(
              context,
            ).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: () => Navigator.push<void>(
              context,
              MaterialPageRoute(
                builder: (_) => Sale(
                  database: database,
                  sync: sync,
                  api: api,
                  onSaleSaved: onRefresh,
                ),
              ),
            ),
            icon: const Icon(Icons.add),
            label: const Text('Agregar venta'),
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(48),
            ),
          ),
          const SizedBox(height: 10),
          if (role == 'ADMIN') FutureBuilder<Map<String, dynamic>>(
            future: dashboardFuture,
            initialData: dashboardSnapshot,
            builder: (context, s) {
              final income =
                  s.data?['income'] as Map<String, dynamic>? ?? const {};
              final shift = s.data?['cash_summary'] as Map<String, dynamic>?;
              final isAdmin = role == 'ADMIN';
              final shiftCashSales =
                  num.tryParse((shift?['ventas_efectivo'] ?? 0).toString()) ?? 0;
              final shiftTransferSales =
                  num.tryParse((shift?['ventas_transferencia'] ?? 0).toString()) ?? 0;
              final alerts =
                  s.data?['alerts'] as List<dynamic>? ?? const <dynamic>[];
              return Column(
                children: [
                  GridView.count(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    crossAxisCount: 2,
                    childAspectRatio: 1.6,
                    crossAxisSpacing: 9,
                    mainAxisSpacing: 9,
                    children: [
                      Metric(
                        title: isAdmin ? 'Ingresos de hoy' : 'Ventas del turno',
                        value: cash(isAdmin ? income['total'] : shiftCashSales + shiftTransferSales),
                        icon: Icons.payments,
                        color: green,
                      ),
                      Metric(
                        title: isAdmin ? 'Ventas' : 'Efectivo',
                        value: isAdmin ? (income['tickets'] ?? 0).toString() : cash(shift?['ventas_efectivo']),
                        icon: Icons.receipt_long,
                        color: Colors.blue,
                      ),
                      Metric(
                        title: isAdmin ? 'Efectivo' : 'Transferencias',
                        value: cash(isAdmin ? income['efectivo'] : shift?['ventas_transferencia']),
                        icon: Icons.payments_outlined,
                        color: green,
                      ),
                      Metric(
                        title: isAdmin ? 'Transferencia' : 'Efectivo esperado',
                        value: cash(isAdmin ? income['transferencia'] : shift?['efectivo_esperado']),
                        icon: Icons.account_balance,
                        color: green,
                      ),
                    ],
                  ),
                  if (alerts.isNotEmpty)
                    Card(
                      color: const Color(0xFFFFF1E8),
                      child: ExpansionTile(
                        leading: const Icon(
                          Icons.inventory_2_outlined,
                          color: Colors.deepOrange,
                        ),
                        title: Text(
                          '${alerts.length} insumos con existencia baja',
                        ),
                        children: alerts.map((item) {
                          final row = item as Map<String, dynamic>;
                          return ListTile(
                            title: Text(row['name'].toString()),
                            trailing: Text(
                              '${row['quantity']} ${row['unit']} · mín. ${row['minimum']}',
                            ),
                          );
                        }).toList(),
                      ),
                    ),
                ],
              );
            },
          ),
          const SizedBox(height: 10),
          if (role == 'ADMIN') StreamBuilder<int>(
            stream: database.watchPendingCount(),
            builder: (context, s) => Card(
              child: ListTile(
                leading: const Icon(Icons.sync, color: orange),
                title: Text(
                  (s.data ?? 0) == 0
                      ? 'Todo sincronizado'
                      : (s.data ?? 0).toString() + ' operaciones pendientes',
                ),
                subtitle: const Text(
                  'Los datos permanecen en el teléfono hasta sincronizar.',
                ),
                trailing: IconButton(
                  onPressed: () => syncNow(context),
                  icon: const Icon(Icons.refresh),
                ),
              ),
            ),
          ),
          if (role == 'ADMIN') StreamBuilder<List<SyncOutboxData>>(
            stream: database.watchSyncErrors(),
            builder: (context, s) {
              final errors = s.data ?? const <SyncOutboxData>[];
              if (errors.isEmpty) return const SizedBox.shrink();
              return Card(
                color: const Color(0xFFFFF1E8),
                child: ExpansionTile(
                  leading: const Icon(
                    Icons.warning_amber,
                    color: Colors.deepOrange,
                  ),
                  title: Text(
                    '${errors.length} operaciones necesitan atención',
                  ),
                  children: errors
                      .map(
                        (event) => ListTile(
                          title: Text(event.eventType),
                          subtitle: Text(
                            event.lastError ?? 'No se pudo sincronizar',
                          ),
                        ),
                      )
                      .toList(),
                ),
              );
            },
          ),
          FutureBuilder<LocalShift?>(
            future: database.getOpenShift(),
            builder: (context, s) => Card(
              child: ListTile(
                leading: const Icon(Icons.point_of_sale, color: green),
                title: Text(s.data == null ? 'Turno cerrado' : 'Turno abierto'),
                subtitle: Text(s.data == null
                    ? 'No hay un turno abierto.'
                    : role == 'ADMIN'
                        ? 'Base: ${cash(s.data!.openingCash)}'
                        : 'Puedes registrar ventas en el turno abierto.'),
              ),
            ),
          ),
        ],
      ),
    ),
  );
  Future<void> syncNow(BuildContext context) async {
    try {
      await api.sync(database);
      await onRefresh();
    } catch (e) {
      showActionMessage(context, e.toString(), error: true);
    }
  }
}

class Metric extends StatelessWidget {
  const Metric({
    super.key,
    required this.title,
    required this.value,
    required this.icon,
    required this.color,
  });
  final String title, value;
  final IconData icon;
  final Color color;
  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.all(13),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Icon(icon, color: color),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                value,
                style: Theme.of(
                  context,
                ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800),
              ),
              Text(
                title,
                style: const TextStyle(fontSize: 12, color: Colors.black54),
              ),
            ],
          ),
        ],
      ),
    ),
  );
}

class Orders extends StatelessWidget {
  const Orders({
    super.key,
    required this.database,
    required this.api,
    required this.sync,
    required this.onRefresh,
  });
  final PosDatabase database;
  final ApiClient api;
  final SyncCoordinator sync;
  final Future<void> Function() onRefresh;
  Future<void> createLocalOrder(BuildContext context) async {
    final saved = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) =>
            Sale(database: database, sync: sync, api: api, asOrder: true),
      ),
    );
    if (saved == true) await onRefresh();
  }

  Future<void> deliver(BuildContext context, CachedOrder order) async {
    final shift = await database.getOpenShift();
    if (!context.mounted) return;
    if (shift == null) {
      showActionMessage(
        context,
        'Abre el turno antes de entregar pedidos.',
        error: true,
      );
      return;
    }
    if (order.source != 'LOCAL') {
      showActionMessage(
        context,
        'Este pedido no está disponible para entrega desde la aplicación.',
        error: true,
      );
      return;
    }
    final payment = await showDialog<Map<String, int>>(
      context: context,
      builder: (context) => PaymentDialog(total: order.total),
    );
    if (payment == null) return;
    final eventId = await database.recordLocalDelivery(
      orderId: order.orderId,
      shiftId: shift.shiftId,
      cash: payment['cash']!,
      transfer: payment['transfer']!,
    );
    await sync.syncNow();
    await onRefresh();
    final event = await database.syncEvent(eventId);
    if (context.mounted) {
      showActionMessage(
        context,
        event?.syncedAt != null
            ? 'Pedido local entregado y registrado en Ventas.'
            : 'Entrega guardada; falta sincronizar: ${event?.lastError ?? 'sin conexión'}',
        error: event?.syncedAt == null,
      );
    }
  }

  @override
  Widget build(BuildContext context) => DefaultTabController(
    length: 1,
    child: Scaffold(
      appBar: AppBar(
        title: const Text('Pedidos'),
        bottom: const TabBar(
          tabs: [Tab(text: 'Local', icon: Icon(Icons.storefront_outlined))],
        ),
        actions: [
          IconButton(onPressed: onRefresh, icon: const Icon(Icons.refresh)),
        ],
      ),
      body: StreamBuilder<List<CachedOrder>>(
        stream: database.watchOrders(),
        builder: (context, snapshot) {
          final rows = snapshot.data ?? const <CachedOrder>[];
          return _orderList(
            context,
            rows
                .where(
                  (row) =>
                      row.source == 'LOCAL' && row.status != 'ENTREGADO',
                )
                .toList(),
          );
        },
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => createLocalOrder(context),
        icon: const Icon(Icons.add),
        label: const Text('Pedido local'),
      ),
    ),
  );
  Widget _orderList(BuildContext context, List<CachedOrder> rows) =>
      RefreshIndicator(
        onRefresh: onRefresh,
        child: rows.isEmpty
            ? ListView(
                children: const [
                  SizedBox(height: 160),
                  EmptyCard('No hay pedidos en esta ventana.'),
                ],
              )
            : ListView.builder(
                padding: const EdgeInsets.all(12),
                itemCount: rows.length,
                itemBuilder: (context, i) {
                  final order = rows[i];
                  return OrderCard(
                    order: order,
                    onFinish: order.status == 'RECIBIDO'
                        ? () => changeStatus(context, order, 'TERMINADO')
                        : null,
                    onCancel: ['RECIBIDO', 'TERMINADO'].contains(order.status)
                        ? () => changeStatus(context, order, 'CANCELADO')
                        : null,
                    onDeliver: order.status == 'TERMINADO'
                        ? () => deliver(context, order)
                        : null,
                  );
                },
              ),
      );
  Future<void> changeStatus(
    BuildContext context,
    CachedOrder order,
    String status,
  ) async {
    final shift = await database.getOpenShift();
    if (!context.mounted) return;
    if (status == 'TERMINADO' && shift == null) {
      showActionMessage(
        context,
        'Abre el turno antes de terminar pedidos.',
        error: true,
      );
      return;
    }
    String reason = '';
    if (status == 'CANCELADO') {
      reason =
          await textInputDialog(
            context,
            title: 'Motivo de cancelación',
            hint: 'Escribe por qué se cancela',
            actionLabel: 'Confirmar',
          ) ??
          '';
      if (!context.mounted) return;
      if (reason.isEmpty) return;
    }
    await database.recordOrderStatus(
      orderId: order.orderId,
      status: status,
      reason: reason,
      shiftId: shift?.shiftId,
    );
    if (!context.mounted) return;
    await sync.syncNow();
    if (!context.mounted) return;
    await onRefresh();
    if (context.mounted)
      showActionMessage(
        context,
        status == 'TERMINADO' ? 'Pedido listo.' : 'Pedido cancelado.',
      );
  }
}

class OrderCard extends StatelessWidget {
  const OrderCard({
    super.key,
    required this.order,
    this.onFinish,
    this.onCancel,
    this.onDeliver,
  });
  final CachedOrder order;
  final VoidCallback? onFinish, onCancel, onDeliver;
  @override
  Widget build(BuildContext context) {
    final color = order.status == 'RECIBIDO'
        ? Colors.blue
        : order.status == 'CANCELADO'
        ? Colors.red
        : order.status == 'ENTREGADO'
        ? green
        : orange;
    List<dynamic> items;
    try {
      items = jsonDecode(order.productsJson) as List<dynamic>;
    } catch (_) {
      items = const [];
    }
    return Card(
      margin: const EdgeInsets.only(bottom: 9),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    order.customerName,
                    style: const TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 16,
                    ),
                  ),
                ),
                Text(
                  'LOCAL · ${order.status}',
                  style: TextStyle(
                    color: color,
                    fontWeight: FontWeight.w800,
                    fontSize: 11,
                  ),
                ),
              ],
            ),
            if (order.phone.isNotEmpty)
              Text(order.phone, style: const TextStyle(color: Colors.black54)),
            if (order.address.isNotEmpty)
              Text(
                'Dirección: ${order.address}',
                style: const TextStyle(color: Colors.black54),
              ),
            const Divider(height: 20),
            ...items.take(4).map((item) {
              if (item is! Map) return const Text('Producto');
              final modifiers = item['modifiers'];
              final notes = item['notes']?.toString() ?? '';
              return Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${item['quantity'] ?? 1} × ${item['name'] ?? 'Producto'}',
                    ),
                    if (modifiers is List && modifiers.isNotEmpty)
                      Text(
                        'Adiciones: ${modifiers.join(', ')}',
                        style: const TextStyle(
                          color: Colors.black54,
                          fontSize: 12,
                        ),
                      ),
                    if (notes.isNotEmpty)
                      Text(
                        'Indicaciones: $notes',
                        style: const TextStyle(
                          color: Colors.black54,
                          fontSize: 12,
                        ),
                      ),
                  ],
                ),
              );
            }),
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(order.paymentMethod),
                Text(
                  cash(order.total),
                  style: const TextStyle(
                    color: green,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ],
            ),
            if (onDeliver != null)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: onDeliver,
                    icon: const Icon(Icons.delivery_dining),
                    label: const Text('Marcar entregado · registrar ingreso'),
                  ),
                ),
              ),
            if (onFinish != null || onCancel != null)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Row(
                  children: [
                    if (onFinish != null)
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: onFinish,
                          icon: const Icon(Icons.check),
                          label: const Text('Terminado'),
                        ),
                      ),
                    if (onFinish != null && onCancel != null)
                      const SizedBox(width: 8),
                    if (onCancel != null)
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: onCancel,
                          icon: const Icon(
                            Icons.cancel_outlined,
                            color: Colors.red,
                          ),
                          label: const Text(
                            'Cancelar',
                            style: TextStyle(color: Colors.red),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class Sale extends StatefulWidget {
  const Sale({
    super.key,
    required this.database,
    required this.sync,
    required this.api,
    this.asOrder = false,
    this.onSaleSaved,
  });
  final PosDatabase database;
  final SyncCoordinator sync;
  final ApiClient api;
  final bool asOrder;
  final Future<void> Function()? onSaleSaved;
  @override
  State<Sale> createState() => _SaleState();
}

class _SaleState extends State<Sale> {
  final cart = <String, int>{};
  final selectedAdditions = <String, List<Map<String, Object?>>>{};
  final deliveryFeeController = TextEditingController(
    text: '$defaultDeliveryFee',
  );
  final mixedCashController = TextEditingController();
  String? selectedCategory;
  String? localOrderRequestId;
  String? message;
  String searchText = '';
  String modality = 'LOCAL';
  String paymentMethod = 'Efectivo';
  late Future<List<CachedSale>> recentSalesFuture;
  bool busy = false;

  @override
  void initState() {
    super.initState();
    recentSalesFuture = widget.database.watchSales().first;
  }

  @override
  void dispose() {
    deliveryFeeController.dispose();
    mixedCashController.dispose();
    super.dispose();
  }

  List<CachedProduct> frequentProducts(
    List<CachedProduct> products,
    List<CachedSale> sales,
  ) {
    final counts = <String, int>{};
    for (final sale in sales.take(30)) {
      try {
        final lines = jsonDecode(sale.productsJson) as List<dynamic>;
        for (final line in lines.whereType<Map>()) {
          final id = (line['productId'] ?? line['product_id'])?.toString();
          final count = int.tryParse('${line['quantity'] ?? 1}') ?? 1;
          if (id != null) counts[id] = (counts[id] ?? 0) + count;
        }
      } catch (_) {}
    }
    final byId = {for (final product in products) product.productId: product};
    final sorted = counts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final frequent = sorted
        .map((entry) => byId[entry.key])
        .whereType<CachedProduct>()
        .take(6)
        .toList();
    if (frequent.isNotEmpty) return frequent;
    return products.take(6).toList();
  }

  void addProduct(CachedProduct product) => setState(() {
    cart[product.productId] = (cart[product.productId] ?? 0) + 1;
    message = null;
  });

  void syncSaleInBackground(String saleId) {
    unawaited(() async {
      try {
        await widget.sync.syncNow();
        final event = await widget.database.syncEvent(saleId);
        if (!mounted || event?.syncedAt == null) return;
        setState(() {
          message = 'Venta guardada en el teléfono y sincronizada con D1.';
        });
      } catch (_) {}
    }());
  }

  int unitPrice(CachedProduct product) {
    final additions = selectedAdditions[product.productId] ?? const [];
    if (additions.isEmpty) return product.price;
    return (additions.last['final_price'] as num?)?.round() ?? product.price;
  }

  Future<void> addInventoryAddition(CachedProduct product) async {
    final inventory = await widget.database.allCachedIngredients();
    if (!mounted) return;
    final available = inventory;
    if (available.isEmpty) {
      showActionMessage(
        context,
        'Primero registra los insumos desde Inventario.',
        error: true,
      );
      return;
    }
    final result = await showDialog<Map<String, Object?>>(
      context: context,
      builder: (_) => InventoryAdditionDialog(
        productName: product.name,
        ingredients: available,
        initialFinalPrice: unitPrice(product),
      ),
    );
    if (result == null || !mounted) return;
    setState(() {
      selectedAdditions.putIfAbsent(product.productId, () => []).add(result);
    });
  }

  Future<void> checkout(List<CachedProduct> products) async {
    if (cart.isEmpty) return;
    final shift = widget.asOrder ? null : await widget.database.getOpenShift();
    if (!mounted) return;
    if (!widget.asOrder && shift == null) {
      setState(() => message = 'Abre un turno antes de registrar ventas.');
      return;
    }
    if (widget.asOrder) {
      final details = await showDialog<Map<String, String>>(
        context: context,
        builder: (context) => const LocalOrderDetailsDialog(),
      );
      if (!mounted || details == null) return;
      setState(() => busy = true);
      try {
        await widget.api.createLocalOrder({
          'client_uuid': localOrderRequestId ??= const Uuid().v4(),
          'customer': details['customer'] ?? '',
          'phone': details['phone'] ?? '',
          'address': details['address'] ?? '',
          'modality': details['modality'] ?? 'LOCAL',
          'items': cart.entries
              .map(
                (entry) => <String, Object?>{
                  'product_id': entry.key,
                  'quantity': entry.value,
                  'inventory_additions':
                      selectedAdditions[entry.key] ?? const [],
                },
              )
              .toList(),
        });
        cart.clear();
        selectedAdditions.clear();
        localOrderRequestId = null;
        if (mounted) Navigator.pop(context, true);
      } catch (e) {
        if (mounted) setState(() => message = e.toString());
      } finally {
        if (mounted) setState(() => busy = false);
      }
      return;
    }
    final subtotal = products
        .where((p) => cart.containsKey(p.productId))
        .fold<int>(0, (n, p) => n + unitPrice(p) * cart[p.productId]!);
    final deliveryFee = modality == 'DOMICILIO'
        ? int.tryParse(deliveryFeeController.text.trim()) ?? defaultDeliveryFee
        : 0;
    if (modality == 'DOMICILIO' && deliveryFee < 0) {
      setState(() => message = 'Revisa la tarifa del domicilio.');
      return;
    }
    final fee = deliveryFee;
    final total = subtotal + fee;
    final cashPart = paymentMethod == 'Efectivo'
        ? total
        : paymentMethod == 'Transferencia'
        ? 0
        : int.tryParse(mixedCashController.text.trim());
    if (cashPart == null || cashPart < 0 || cashPart > total) {
      setState(() => message = 'Revisa cuánto se pagó en efectivo.');
      return;
    }
    final payment = <String, int>{
      'cash': cashPart,
      'transfer': total - cashPart,
    };
    final options = <String, Object?>{
      'source': 'LOCAL',
      'modality': modality,
      'customer': '',
      'address': '',
      'delivery_fee': fee,
    };
    setState(() => busy = true);
    try {
      final saleId = await widget.database.recordSale(
        shiftId: shift!.shiftId,
        items: cart.entries
            .map(
              (e) => <String, Object?>{
                'product_id': e.key,
                'quantity': e.value,
                'notes': '',
                'inventory_additions': selectedAdditions[e.key] ?? const [],
              },
            )
            .toList(),
        cash: payment['cash']!,
        transfer: payment['transfer']!,
        deliveryFee: options['delivery_fee'] as int? ?? 0,
        modality: options['modality'] as String? ?? 'LOCAL',
        source: options['source'] as String? ?? 'LOCAL',
        customer: options['customer'] as String? ?? '',
        address: options['address'] as String? ?? '',
        note: '',
      );
      cart.clear();
      selectedAdditions.clear();
      setState(() {
        recentSalesFuture = widget.database.watchSales().first;
        mixedCashController.clear();
        message = 'Venta guardada en el teléfono. Sincronizará en segundo plano.';
      });
      syncSaleInBackground(saleId);
      final onSaleSaved = widget.onSaleSaved;
      if (onSaleSaved != null) unawaited(onSaleSaved());
    } catch (e) {
      setState(() => message = e.toString());
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(widget.asOrder ? 'Nuevo pedido local' : 'Venta rápida'),
    ),
    body: StreamBuilder<List<CachedProduct>>(
      stream: widget.database.watchCatalog(),
      builder: (context, s) {
        final products = s.data ?? const <CachedProduct>[];
        final saleProducts = products
            .where(
              (product) =>
                  !product.category.trim().toLowerCase().contains('adicion'),
            )
            .toList();
        final categories =
            saleProducts
                .map((product) => product.category.trim())
                .where((category) => category.isNotEmpty)
                .toSet()
                .toList()
              ..sort();
        final visibleProducts = saleProducts.where((p) {
          final matchesCategory =
              selectedCategory == null || p.category == selectedCategory;
          final matchesSearch =
              searchText.isEmpty ||
              p.name.toLowerCase().contains(searchText.toLowerCase());
          return matchesCategory && matchesSearch;
        }).toList();
        if (selectedCategory != null &&
            !categories.contains(selectedCategory)) {
          selectedCategory = null;
        }
        final subtotal = saleProducts
            .where((p) => cart.containsKey(p.productId))
            .fold<int>(0, (n, p) => n + unitPrice(p) * cart[p.productId]!);
        final deliveryFee = modality == 'DOMICILIO'
            ? int.tryParse(deliveryFeeController.text) ?? defaultDeliveryFee
            : 0;
        final total = subtotal + deliveryFee;
        return Column(
          children: [
            if (message != null)
              Padding(
                padding: const EdgeInsets.all(8),
                child: Text(
                  message!,
                  style: TextStyle(
                    color: message!.startsWith('Venta guardada')
                        ? green
                        : Colors.red,
                  ),
                ),
              ),
            if (!widget.asOrder)
              FutureBuilder<List<CachedSale>>(
                future: recentSalesFuture,
                builder: (context, salesSnapshot) {
                  final frequent = frequentProducts(
                    saleProducts,
                    salesSnapshot.data ?? const <CachedSale>[],
                  );
                  if (frequent.isEmpty) return const SizedBox.shrink();
                  return SizedBox(
                    height: 58,
                    child: ListView(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      children: [
                        Padding(
                          padding: EdgeInsets.only(right: 8, top: 10),
                          child: Text(
                            salesSnapshot.data?.isNotEmpty == true
                                ? 'Más vendidos'
                                : 'Acceso rápido',
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
                        ),
                        ...frequent.map((product) => Padding(
                          padding: const EdgeInsets.only(right: 7),
                          child: ActionChip(
                            avatar: const Icon(Icons.add, size: 17),
                            label: Text('${product.name} · ${cash(product.price)}'),
                            onPressed: () => addProduct(product),
                          ),
                        )),
                      ],
                    ),
                  );
                },
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 2),
              child: TextField(
                onChanged: (value) => setState(() => searchText = value.trim()),
                decoration: InputDecoration(
                  isDense: true,
                  prefixIcon: const Icon(Icons.search),
                  hintText: 'Buscar producto',
                  suffixIcon: searchText.isEmpty
                      ? null
                      : IconButton(
                          onPressed: () => setState(() => searchText = ''),
                          icon: const Icon(Icons.close),
                        ),
                  border: const OutlineInputBorder(),
                ),
              ),
            ),
            if (categories.length > 1)
              SizedBox(
                height: 52,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ChoiceChip(
                        label: const Text('Todas'),
                        selected: selectedCategory == null,
                        onSelected: (_) =>
                            setState(() => selectedCategory = null),
                      ),
                    ),
                    ...categories.map(
                      (category) => Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: ChoiceChip(
                          label: Text(category),
                          selected: selectedCategory == category,
                          onSelected: (_) =>
                              setState(() => selectedCategory = category),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            Expanded(
              child: products.isEmpty
                  ? const EmptyCard('Conéctate para descargar el catálogo.')
                  : saleProducts.isEmpty
                  ? const EmptyCard(
                      'No hay productos de venta. Las adiciones salen directamente de los insumos y se agregan desde cada producto.',
                    )
                  : visibleProducts.isEmpty
                  ? const EmptyCard('No hay productos en esta categoría.')
                  : ListView.builder(
                      itemCount: visibleProducts.length,
                      itemBuilder: (context, i) {
                        final p = visibleProducts[i];
                        final qty = cart[p.productId] ?? 0;
                        return Card(
                          child: ListTile(
                            title: Text(
                              p.name,
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            subtitle: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '${p.category} · ${cash(unitPrice(p))}'
                                  '${selectedAdditions[p.productId]?.isNotEmpty == true ? '\nAdiciones: ${selectedAdditions[p.productId]!.map((item) => '${item['quantity']} ${item['unit']} ${item['name']}').join(', ')}' : ''}',
                                ),
                                TextButton.icon(
                                  onPressed: () => addInventoryAddition(p),
                                  icon: const Icon(Icons.add, size: 18),
                                  label: const Text('Agregar adición'),
                                  style: TextButton.styleFrom(
                                    visualDensity: VisualDensity.compact,
                                    padding: EdgeInsets.zero,
                                  ),
                                ),
                              ],
                            ),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  onPressed: qty == 0
                                      ? null
                                      : () => setState(() {
                                          if (qty == 1) {
                                            cart.remove(p.productId);
                                            selectedAdditions.remove(
                                              p.productId,
                                            );
                                          } else {
                                            cart[p.productId] = qty - 1;
                                          }
                                        }),
                                  icon: const Icon(Icons.remove_circle_outline),
                                ),
                                Text(qty.toString()),
                                IconButton(
                                  onPressed: () => setState(
                                    () => cart[p.productId] = qty + 1,
                                  ),
                                  icon: const Icon(
                                    Icons.add_circle,
                                    color: green,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
            ),
            if (!widget.asOrder)
              Card(
                margin: const EdgeInsets.fromLTRB(10, 8, 10, 4),
                color: const Color(0xFFE8F2EE),
                elevation: 2,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                  side: const BorderSide(color: Color(0xFF8AB5A5), width: 1.2),
                ),
                clipBehavior: Clip.antiAlias,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 210),
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                      const Row(
                        children: [
                          Icon(Icons.tune, color: green, size: 19),
                          SizedBox(width: 8),
                          Text(
                            'Entrega y pago',
                            style: TextStyle(
                              color: green,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      DropdownButtonFormField<String>(
                        value: paymentMethod,
                        isDense: true,
                        decoration: const InputDecoration(
                          labelText: 'Forma de pago',
                          filled: true,
                          fillColor: Colors.white,
                          contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                          border: OutlineInputBorder(),
                        ),
                        items: const [
                          DropdownMenuItem(value: 'Efectivo', child: Text('Efectivo')),
                          DropdownMenuItem(value: 'Transferencia', child: Text('Transferencia')),
                          DropdownMenuItem(value: 'Mixto', child: Text('Mixto')),
                        ],
                        onChanged: (value) => setState(() => paymentMethod = value ?? 'Efectivo'),
                      ),
                      if (paymentMethod == 'Mixto')
                        TextField(
                          controller: mixedCashController,
                          onChanged: (_) => setState(() {}),
                          keyboardType: TextInputType.number,
                          decoration: InputDecoration(
                            isDense: true,
                            labelText: 'Parte en efectivo',
                            filled: true,
                            fillColor: Colors.white,
                            contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                            border: const OutlineInputBorder(),
                            helperText: 'Transferencia: ${cash((total - (int.tryParse(mixedCashController.text) ?? 0)).clamp(0, total))}',
                          ),
                        ),
                      SwitchListTile(
                        dense: true,
                        visualDensity: VisualDensity.compact,
                        contentPadding: EdgeInsets.zero,
                        title: const Text(
                          '¿Es domicilio?',
                          style: TextStyle(fontWeight: FontWeight.w700),
                        ),
                        value: modality == 'DOMICILIO',
                        onChanged: (value) => setState(
                          () => modality = value ? 'DOMICILIO' : 'LOCAL',
                        ),
                      ),
                      if (modality == 'DOMICILIO') ...[
                        TextField(
                          controller: deliveryFeeController,
                          onChanged: (_) => setState(() {}),
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            isDense: true,
                            labelText: 'Tarifa de domicilio',
                            prefixText: '\$ ',
                            filled: true,
                            fillColor: Colors.white,
                            contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                            border: OutlineInputBorder(),
                          ),
                        ),
                      ],
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            const Text('Total', style: TextStyle(fontWeight: FontWeight.w700)),
                            Text(cash(total), style: const TextStyle(fontWeight: FontWeight.w800, color: green)),
                          ],
                        ),
                      ),
                      ],
                    ),
                  ),
                ),
              ),
            if (!widget.asOrder)
              StreamBuilder<int>(
                stream: widget.database.watchPendingCount(),
                builder: (context, pending) => Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
                  child: Row(
                    children: [
                      Icon(
                        (pending.data ?? 0) == 0 ? Icons.cloud_done : Icons.cloud_upload_outlined,
                        size: 17,
                        color: (pending.data ?? 0) == 0 ? green : orange,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          (pending.data ?? 0) == 0
                              ? 'Datos locales sincronizados'
                              : '${pending.data} operaciones guardadas aquí; se sincronizan en segundo plano',
                          style: const TextStyle(fontSize: 11, color: Colors.black54),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: FilledButton(
                  onPressed: busy || cart.isEmpty
                      ? null
                      : () => checkout(saleProducts),
                  style: FilledButton.styleFrom(
                    minimumSize: const Size.fromHeight(50),
                  ),
                  child: Text(
                    busy
                        ? 'Guardando…'
                        : widget.asOrder
                        ? 'Guardar pedido · ${cash(total)}'
                        : 'Cobrar · ${cash(total)}',
                  ),
                ),
              ),
            ),
          ],
        );
      },
    ),
  );
}

class InventoryAdditionDialog extends StatefulWidget {
  const InventoryAdditionDialog({
    super.key,
    required this.productName,
    required this.ingredients,
    required this.initialFinalPrice,
  });

  final String productName;
  final List<CachedIngredient> ingredients;
  final int initialFinalPrice;

  @override
  State<InventoryAdditionDialog> createState() =>
      _InventoryAdditionDialogState();
}

class _InventoryAdditionDialogState extends State<InventoryAdditionDialog> {
  late final price = TextEditingController(
    text: widget.initialFinalPrice.toString(),
  );
  final quantity = TextEditingController(text: '1');
  late String? ingredientId = widget.ingredients.first.ingredientId;
  String? error;

  @override
  void dispose() {
    price.dispose();
    quantity.dispose();
    super.dispose();
  }

  void add() {
    final selected = widget.ingredients
        .where((item) => item.ingredientId == ingredientId)
        .toList();
    final finalPrice = int.tryParse(price.text.trim());
    final amount = double.tryParse(quantity.text.trim());
    if (selected.isEmpty ||
        amount == null ||
        amount <= 0 ||
        (selected.first.unit == 'UNIDAD' && amount % 1 != 0) ||
        finalPrice == null ||
        finalPrice < 0) {
      setState(
        () => error = 'Revisa la cantidad y el precio final.',
      );
      return;
    }
    final ingredient = selected.first;
    Navigator.pop(context, <String, Object?>{
      'ingredient_id': ingredient.ingredientId,
      'name': ingredient.name,
      'unit': ingredient.unit,
      'quantity': amount,
      'final_price': finalPrice,
    });
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text('Agregar adición · ${widget.productName}'),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          DropdownButtonFormField<String>(
            value: ingredientId,
            decoration: const InputDecoration(
              labelText: 'Insumo del inventario',
            ),
            items: widget.ingredients
                .map(
                  (item) => DropdownMenuItem(
                    value: item.ingredientId,
                    child: Text('${item.name} · ${item.quantity} ${item.unit}'),
                  ),
                )
                .toList(),
            onChanged: (value) => setState(() {
              ingredientId = value;
              final item = widget.ingredients
                  .where((ingredient) => ingredient.ingredientId == value)
                  .first;
              quantity.text = '1';
              error = null;
            }),
          ),
          const SizedBox(height: 8),
          if (ingredientId != null)
            TextField(
              controller: quantity,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: InputDecoration(
                labelText:
                    'Cantidad a agregar (${widget.ingredients.where((item) => item.ingredientId == ingredientId).first.unit})',
              ),
            ),
          if (ingredientId != null)
            const Text('La cantidad se aplica por cada unidad del producto.'),
          TextField(
            controller: price,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(
              labelText: 'Precio final del producto con esta adición',
              prefixText: '\$ ',
            ),
          ),
          if (error != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(error!, style: const TextStyle(color: Colors.red)),
            ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Volver'),
      ),
      FilledButton(onPressed: add, child: const Text('Agregar')),
    ],
  );
}

class LocalOrderDetailsDialog extends StatefulWidget {
  const LocalOrderDetailsDialog({super.key});
  @override
  State<LocalOrderDetailsDialog> createState() =>
      _LocalOrderDetailsDialogState();
}

class _LocalOrderDetailsDialogState extends State<LocalOrderDetailsDialog> {
  final customer = TextEditingController();
  final phone = TextEditingController();
  final address = TextEditingController();
  String modality = 'LOCAL';
  @override
  void dispose() {
    customer.dispose();
    phone.dispose();
    address.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Datos del pedido local'),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: customer,
            decoration: const InputDecoration(labelText: 'Nombre (opcional)'),
          ),
          TextField(
            controller: phone,
            keyboardType: TextInputType.phone,
            decoration: const InputDecoration(labelText: 'Celular (opcional)'),
          ),
          DropdownButtonFormField<String>(
            value: modality,
            decoration: const InputDecoration(labelText: 'Entrega'),
            items: const [
              DropdownMenuItem(
                value: 'LOCAL',
                child: Text('Recoge en el local'),
              ),
              DropdownMenuItem(value: 'DOMICILIO', child: Text('Domicilio')),
            ],
            onChanged: (value) => setState(() => modality = value ?? 'LOCAL'),
          ),
          TextField(
            controller: address,
            decoration: const InputDecoration(
              labelText: 'Dirección (opcional)',
            ),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Volver'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, {
          'customer': customer.text.trim(),
          'phone': phone.text.trim(),
          'address': address.text.trim(),
          'modality': modality,
        }),
        child: const Text('Guardar pedido'),
      ),
    ],
  );
}

class PaymentDialog extends StatefulWidget {
  const PaymentDialog({super.key, required this.total});
  final int total;
  @override
  State<PaymentDialog> createState() => _PaymentDialogState();
}

class _PaymentDialogState extends State<PaymentDialog> {
  String method = 'Efectivo';
  final cashController = TextEditingController();
  @override
  void dispose() {
    cashController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cashPart = method == 'Efectivo'
        ? widget.total
        : method == 'Transferencia'
        ? 0
        : int.tryParse(cashController.text) ?? 0;
    final transferPart = widget.total - cashPart;
    return AlertDialog(
      title: const Text('Confirmar cobro'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            cash(widget.total),
            style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800),
          ),
          RadioListTile<String>(
            title: const Text('Efectivo'),
            value: 'Efectivo',
            groupValue: method,
            onChanged: (v) => setState(() => method = v!),
          ),
          RadioListTile<String>(
            title: const Text('Transferencia'),
            value: 'Transferencia',
            groupValue: method,
            onChanged: (v) => setState(() => method = v!),
          ),
          RadioListTile<String>(
            title: const Text('Pago mixto'),
            value: 'Mixto',
            groupValue: method,
            onChanged: (v) => setState(() => method = v!),
          ),
          if (method == 'Mixto')
            TextField(
              controller: cashController,
              onChanged: (_) => setState(() {}),
              keyboardType: TextInputType.number,
              decoration: InputDecoration(
                labelText: 'Parte en efectivo · restante transferencia',
                helperText: 'Transferencia: ${cash(transferPart)}',
              ),
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Volver'),
        ),
        FilledButton(
          onPressed: cashPart < 0 || cashPart > widget.total
              ? null
              : () => Navigator.pop(context, <String, int>{
                  'cash': cashPart,
                  'transfer': transferPart,
                }),
          child: const Text('Guardar venta'),
        ),
      ],
    );
  }
}

class Cash extends StatefulWidget {
  const Cash({
    super.key,
    required this.database,
    required this.api,
    required this.sync,
    required this.role,
    required this.isActive,
  });
  final PosDatabase database;
  final ApiClient api;
  final SyncCoordinator sync;
  final String role;
  final bool isActive;
  @override
  State<Cash> createState() => _CashState();
}

class CashExpenseDialog extends StatefulWidget {
  const CashExpenseDialog({super.key});

  @override
  State<CashExpenseDialog> createState() => _CashExpenseDialogState();
}

class _CashExpenseDialogState extends State<CashExpenseDialog> {
  final amount = TextEditingController();
  final note = TextEditingController();
  String paymentMethod = 'Efectivo';
  String? error;

  @override
  void dispose() {
    amount.dispose();
    note.dispose();
    super.dispose();
  }

  void save() {
    final value = int.tryParse(amount.text.trim());
    final reason = note.text.trim();
    if (value == null || value < 1 || reason.isEmpty) {
      setState(() => error = 'Ingresa un valor y el motivo del gasto.');
      return;
    }
    Navigator.pop(context, <String, Object?>{
      'amount': value,
      'note': reason,
      'payment_method': paymentMethod,
    });
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Registrar gasto'),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: amount,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(
              labelText: 'Valor del gasto',
              prefixText: '\$ ',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: note,
            decoration: const InputDecoration(
              labelText: 'Motivo',
              hintText: 'Ej. compra de hielo',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 10),
          DropdownButtonFormField<String>(
            value: paymentMethod,
            decoration: const InputDecoration(
              labelText: 'Se pagó con',
              border: OutlineInputBorder(),
            ),
            items: const [
              DropdownMenuItem(value: 'Efectivo', child: Text('Efectivo')),
              DropdownMenuItem(
                value: 'Transferencia',
                child: Text('Transferencia'),
              ),
            ],
            onChanged: (value) =>
                setState(() => paymentMethod = value ?? 'Efectivo'),
          ),
          if (error != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(error!, style: const TextStyle(color: Colors.red)),
            ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancelar'),
      ),
      FilledButton(onPressed: save, child: const Text('Guardar gasto')),
    ],
  );
}

class _CashState extends State<Cash> {
  String? message;
  String? signedInUserId;
  late Future<Map<String, dynamic>> dashboardFuture;
  Timer? dashboardRefreshTimer;

  @override
  void initState() {
    super.initState();
    dashboardFuture = dashboardWithOfflineCache(widget.api, widget.database);
    widget.api.userId.then((id) {
      if (!mounted) return;
      if (widget.isActive) {
        setState(() => signedInUserId = id);
      } else {
        signedInUserId = id;
      }
    });
    updatePolling();
  }

  Future<Map<String, dynamic>> loadSharedDashboard() async {
    final data = await dashboardWithOfflineCache(widget.api, widget.database);
    await widget.database.cacheSharedShift(
      data['open_shift'] as Map<String, dynamic>?,
    );
    if (mounted && widget.isActive) setState(() {});
    return data;
  }

  void updatePolling() {
    dashboardRefreshTimer?.cancel();
    dashboardRefreshTimer = null;
    if (!widget.isActive) return;
    dashboardRefreshTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      if (mounted) {
        setState(() {
          dashboardFuture = loadSharedDashboard();
        });
      }
    });
  }

  @override
  void dispose() {
    dashboardRefreshTimer?.cancel();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant Cash oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isActive != widget.isActive) {
      updatePolling();
      if (widget.isActive) dashboardFuture = loadSharedDashboard();
    }
  }

  Widget cashSummaryLine(String label, String value, {bool bold = false}) =>
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(child: Text(label)),
            Text(
              value,
              style: TextStyle(
                color: bold ? green : null,
                fontWeight: bold ? FontWeight.w800 : FontWeight.w600,
              ),
            ),
          ],
        ),
      );

  Future<int?> amount(String title) async {
    final value = await textInputDialog(
      context,
      title: title,
      keyboardType: TextInputType.number,
      actionLabel: 'Continuar',
    );
    return int.tryParse(value ?? '');
  }

  Future<void> open() async {
    final opening = await amount('Base inicial en efectivo');
    if (opening == null || !mounted) return;
    final user = await widget.api.userId ?? 'env-admin';
    final shift = const Uuid().v4();
    await widget.database.saveShift(
      id: shift,
      userId: user,
      openingCash: opening,
      openedAt: DateTime.now().toUtc(),
    );
    await widget.database.enqueue('shift_open', {
      'shift_id': shift,
      'opening_cash': opening,
    });
    await widget.sync.syncNow();
    if (mounted) {
      setState(() {
        message = 'Turno abierto con base de ${cash(opening)}';
        dashboardFuture = loadSharedDashboard();
      });
    }
  }

  Future<void> expense(LocalShift shift) async {
    final movement = await showDialog<Map<String, Object?>>(
      context: context,
      builder: (_) => const CashExpenseDialog(),
    );
    if (movement == null || !mounted) return;
    await widget.database.enqueue('cash_movement', {
      'shift_id': shift.shiftId,
      'movement_type': 'GASTO',
      'amount': movement['amount'],
      'note': movement['note'],
      'payment_method': movement['payment_method'],
    });
    await widget.sync.syncNow();
    if (mounted) {
      setState(() {
        message = 'Gasto registrado.';
        dashboardFuture = loadSharedDashboard();
      });
    }
  }

  Future<void> addBase(LocalShift shift) async {
    final value = await amount('Aporte adicional de base');
    if (value == null || value < 1 || !mounted) return;
    final reason = await textInputDialog(
      context,
      title: 'Motivo del aporte',
      hint: 'Ej. cambio inicial adicional',
    );
    if (reason == null || reason.isEmpty || !mounted) return;
    await widget.database.enqueue('cash_movement', {
      'shift_id': shift.shiftId,
      'movement_type': 'APORTE_BASE',
      'amount': value,
      'note': reason,
    });
    await widget.sync.syncNow();
    if (mounted) {
      setState(() {
        message = 'Aporte de base registrado.';
        dashboardFuture = loadSharedDashboard();
      });
    }
  }

  Future<void> closeShift(LocalShift shift) async {
    final countedCash = await amount('Efectivo contado');
    if (countedCash == null || !mounted) return;
    final transfer = await amount('Transferencias contadas');
    if (transfer == null || !mounted) return;
    await widget.database.enqueue('shift_close', {
      'shift_id': shift.shiftId,
      'counted_cash': countedCash,
      'counted_transfer': transfer,
    });
    await widget.database.closeShiftLocal(shift.shiftId);
    await widget.sync.syncNow();
    final result = await widget.database.latestCloseResult();
    if (mounted)
      setState(() {
        message = result == null
            ? 'Cierre guardado. Se calculará cuando el teléfono se conecte.'
            : 'Cierre sincronizado · diferencia efectivo (contado − esperado): ${cash(result['difference_cash'])} · transferencia: ${cash(result['difference_transfer'])}.';
        dashboardFuture = loadSharedDashboard();
      });
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Caja y turnos'),
      actions: [
        IconButton(
          tooltip: 'Actualizar cajas',
          onPressed: () => setState(() {
            dashboardFuture = loadSharedDashboard();
          }),
          icon: const Icon(Icons.refresh),
        ),
      ],
    ),
    body: FutureBuilder<LocalShift?>(
      future: widget.database.getOpenShift(),
      builder: (context, s) {
        final shift = s.data;
        if (widget.role != 'ADMIN') {
          return FutureBuilder<Map<String, dynamic>>(
            future: dashboardFuture,
            builder: (context, dashboard) {
              final remoteShift = dashboard.data?['open_shift'] as Map<String, dynamic>?;
              final open = shift != null || remoteShift != null;
              final owner = remoteShift?['owner_name']?.toString();
              return ListView(
                padding: const EdgeInsets.all(14),
                children: [
                  Card(
                    child: ListTile(
                      leading: Icon(
                        open ? Icons.lock_open : Icons.lock_outline,
                        color: open ? green : orange,
                      ),
                      title: Text(open ? 'Turno abierto' : 'No hay turno abierto'),
                      subtitle: Text(
                        open
                            ? owner == null || owner.isEmpty
                                ? 'Puedes registrar ventas en la caja compartida.'
                                : 'Abierto por $owner. Puedes registrar ventas en esta caja.'
                            : 'Solicita al administrador que abra el turno para registrar ventas.',
                      ),
                    ),
                  ),
                  if (dashboard.hasError)
                    const Card(
                      child: ListTile(
                        leading: Icon(Icons.cloud_off, color: orange),
                        title: Text('Estado guardado en este teléfono'),
                        subtitle: Text('Se actualizará al recuperar la conexión.'),
                      ),
                    ),
                ],
              );
            },
          );
        }
        return ListView(
          padding: const EdgeInsets.all(14),
          children: [
            FutureBuilder<Map<String, dynamic>>(
              future: dashboardFuture,
              builder: (context, dashboard) {
                final shifts = dashboard.data?['open_shifts'] as List<dynamic>? ?? const [];
                if (shifts.isEmpty) return const SizedBox.shrink();
                return Card(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(14, 8, 14, 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Cajas abiertas · se actualiza cada 15 segundos',
                          style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
                        ),
                        const SizedBox(height: 4),
                        ...shifts.map((value) {
                          final row = value as Map<String, dynamic>;
                          return ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: const Icon(Icons.point_of_sale, color: green),
                            title: Text(row['user_name']?.toString() ?? 'Usuario'),
                            subtitle: Text(
                              'Ventas ${cash(row['ventas_total'])} · Transferencia neta ${cash(row['transferencia_neta'])}',
                            ),
                            trailing: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                const Text('Efectivo esperado', style: TextStyle(fontSize: 10)),
                                Text(cash(row['efectivo_esperado']), style: const TextStyle(fontWeight: FontWeight.w800)),
                              ],
                            ),
                          );
                        }),
                      ],
                    ),
                  ),
                );
              },
            ),
            if (message != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(message!, style: const TextStyle(color: green)),
              ),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      shift == null ? 'Caja cerrada' : 'Caja compartida abierta',
                      style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    if (shift != null)
                      Text('Base inicial: ' + cash(shift.openingCash)),
                    const SizedBox(height: 12),
                    if (shift == null)
                      FilledButton.icon(
                        onPressed: open,
                        icon: const Icon(Icons.lock_open),
                        label: const Text('Abrir turno'),
                      )
                    else ...[
                      OutlinedButton.icon(
                        onPressed: () => expense(shift),
                        icon: const Icon(Icons.remove_circle_outline),
                        label: const Text('Registrar gasto'),
                      ),
                      OutlinedButton.icon(
                        onPressed: () => addBase(shift),
                        icon: const Icon(Icons.add_circle_outline),
                        label: const Text('Aportar a la base'),
                      ),
                      if (widget.role == 'ADMIN' ||
                          shift.userId == signedInUserId)
                        FilledButton.icon(
                          onPressed: () => closeShift(shift),
                          icon: const Icon(Icons.lock),
                          label: const Text('Cerrar turno · hacer cuadre'),
                        )
                      else
                        const Padding(
                          padding: EdgeInsets.only(top: 8),
                          child: Text(
                            'El turno lo abrió otro usuario. Solo quien lo abrió o ADMIN puede cerrarlo.',
                            style: TextStyle(color: Colors.black54),
                          ),
                        ),
                    ],
                  ],
                ),
              ),
            ),
            if (shift != null)
              FutureBuilder<Map<String, dynamic>>(
                future: dashboardFuture,
                builder: (context, dashboard) {
                  final summary =
                      dashboard.data?['cash_summary'] as Map<String, dynamic>?;
                  if (summary == null) {
                    return Card(
                      child: ListTile(
                        leading: const Icon(Icons.sync, color: orange),
                        title: const Text('Resumen de caja del turno'),
                        subtitle: Text(
                          dashboard.hasError
                              ? 'No se pudo consultar el Worker. Al sincronizar se actualizarán estos saldos.'
                              : dashboard.connectionState !=
                                    ConnectionState.done
                              ? 'Cargando ventas y gastos del turno…'
                              : 'El turno aún no se sincroniza con D1. Conéctate para ver sus movimientos.',
                        ),
                      ),
                    );
                  }
                  return Card(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Resumen de caja del turno',
                            style: Theme.of(context).textTheme.titleMedium
                                ?.copyWith(fontWeight: FontWeight.w800),
                          ),
                          const SizedBox(height: 8),
                          GridView.count(
                            shrinkWrap: true,
                            physics: const NeverScrollableScrollPhysics(),
                            crossAxisCount: 2,
                            childAspectRatio: 1.65,
                            crossAxisSpacing: 8,
                            mainAxisSpacing: 8,
                            children: [
                              Metric(
                                title: 'Efectivo esperado',
                                value: cash(summary['efectivo_esperado']),
                                icon: Icons.payments_outlined,
                                color: green,
                              ),
                              Metric(
                                title: 'Transferencia neta',
                                value: cash(summary['transferencia_neta']),
                                icon: Icons.account_balance,
                                color: green,
                              ),
                              Metric(
                                title: 'Ventas del turno',
                                value: cash(
                                  (summary['ventas_efectivo'] as num? ?? 0) +
                                      (summary['ventas_transferencia']
                                              as num? ??
                                          0),
                                ),
                                icon: Icons.point_of_sale,
                                color: Colors.blue,
                              ),
                              Metric(
                                title: 'Gastos del turno',
                                value: cash(
                                  (summary['gastos_efectivo'] as num? ?? 0) +
                                      (summary['gastos_transferencia']
                                              as num? ??
                                          0),
                                ),
                                icon: Icons.outbox_outlined,
                                color: orange,
                              ),
                            ],
                          ),
                          const Divider(height: 20),
                          cashSummaryLine(
                            'Base inicial · sencillo, no es ganancia',
                            cash(summary['base_inicial']),
                          ),
                          cashSummaryLine(
                            'Ventas en efectivo',
                            '+ ${cash(summary['ventas_efectivo'])}',
                          ),
                          cashSummaryLine(
                            'Gastos pagados en efectivo',
                            '− ${cash(summary['gastos_efectivo'])}',
                          ),
                          if ((summary['aportes_base'] as num? ?? 0) > 0)
                            cashSummaryLine(
                              'Aportes adicionales a la base',
                              '+ ${cash(summary['aportes_base'])}',
                            ),
                          const Divider(height: 18),
                          cashSummaryLine(
                            'Efectivo esperado en caja',
                            cash(summary['efectivo_esperado']),
                            bold: true,
                          ),
                          const SizedBox(height: 8),
                          cashSummaryLine(
                            'Ventas por transferencia',
                            '+ ${cash(summary['ventas_transferencia'])}',
                          ),
                          cashSummaryLine(
                            'Gastos pagados por transferencia',
                            '− ${cash(summary['gastos_transferencia'])}',
                          ),
                          const Divider(height: 18),
                          cashSummaryLine(
                            'Saldo neto por transferencia',
                            cash(summary['transferencia_neta']),
                            bold: true,
                          ),
                          const SizedBox(height: 8),
                          const Text(
                            'Al cerrar, cuenta el efectivo físico. El cuadre es: efectivo contado − efectivo esperado. Positivo significa sobrante; negativo, faltante.',
                            style: TextStyle(
                              fontSize: 12,
                              color: Colors.black54,
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              )
            else
              const Card(
                child: Padding(
                  padding: EdgeInsets.all(14),
                  child: Text(
                    'La base inicial es sencillo para dar vueltas, no es ganancia. El efectivo esperado se calcula con base inicial + ventas en efectivo + aportes − gastos en efectivo. Las transferencias se calculan por separado: ventas por transferencia − gastos por transferencia. Al cerrar, el cuadre es efectivo contado − efectivo esperado.',
                  ),
                ),
              ),
            StreamBuilder<int>(
              stream: widget.database.watchPendingCount(),
              builder: (context, p) => Card(
                child: ListTile(
                  leading: const Icon(Icons.sync, color: orange),
                  title: Text(
                    (p.data ?? 0).toString() + ' pendientes de sincronizar',
                  ),
                  subtitle: const Text(
                    'Los movimientos pendientes se aplican al saldo cuando se sincronizan.',
                  ),
                ),
              ),
            ),
          ],
        );
      },
    ),
  );
}

class More extends StatelessWidget {
  const More({
    super.key,
    required this.database,
    required this.api,
    required this.sync,
    required this.role,
    required this.onRefresh,
    required this.onLogout,
  });
  final PosDatabase database;
  final ApiClient api;
  final SyncCoordinator sync;
  final String role;
  final Future<void> Function() onRefresh;
  final VoidCallback onLogout;
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Más')),
    body: ListView(
      padding: const EdgeInsets.all(12),
      children: [
        Card(
          child: ListTile(
            leading: const Icon(Icons.verified_user, color: green),
            title: Text(role),
            subtitle: const Text('Permisos del usuario activo'),
          ),
        ),
        ListTileCard(
            title: 'Inventario',
            subtitle: 'Existencias, compras, mermas y ajustes',
            icon: Icons.inventory_2,
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) =>
                    Inventory(database: database, role: role, sync: sync),
              ),
            ),
          ),
        if (role == 'ADMIN')
          ListTileCard(
            title: 'Administración',
            subtitle: 'Productos, insumos, recetas y cajeros',
            icon: Icons.settings,
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => AdminPage(
                  database: database,
                  api: api,
                  onRefresh: onRefresh,
                ),
              ),
            ),
          ),
        if (role == 'ADMIN')
          ListTileCard(
            title: 'Auditoría',
            subtitle: 'Cambios sensibles y motivos',
            icon: Icons.fact_check,
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => Audit(api: api)),
            ),
          ),
        if (role == 'ADMIN')
          ListTileCard(
            title: 'Reportes',
            subtitle: 'Ingresos, costos, utilidad y horas pico',
            icon: Icons.analytics,
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => Reports(api: api, database: database, sync: sync, role: role),
              ),
            ),
          ),
        if (role == 'ADMIN')
          ListTileCard(
            title: 'Estadísticas',
            subtitle: 'Evolución, productos y períodos',
            icon: Icons.bar_chart,
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => StatisticsDashboard(
                  api: api,
                  database: database,
                ),
              ),
            ),
          ),
        if (role == 'ADMIN')
          ListTileCard(
            title: 'Actualizar datos',
            subtitle: 'Catálogo, pedidos e inventario',
            icon: Icons.refresh,
            onTap: onRefresh,
          ),
        OutlinedButton.icon(
          onPressed: onLogout,
          icon: const Icon(Icons.logout),
          label: const Text('Cerrar sesión'),
        ),
      ],
    ),
  );
}

class Inventory extends StatefulWidget {
  const Inventory({
    super.key,
    required this.database,
    required this.role,
    required this.sync,
  });
  final PosDatabase database;
  final String role;
  final SyncCoordinator sync;
  @override
  State<Inventory> createState() => _InventoryState();
}

class _InventoryState extends State<Inventory> {
  Future<void> movement(CachedIngredient ingredient, String type) async {
    final shift = type == 'inventory_purchase'
        ? await widget.database.getOpenShift()
        : null;
    if (!mounted) return;
    final values = await showDialog<List<String>>(
      context: context,
      builder: (_) => InventoryMovementDialog(
        ingredient: ingredient,
        type: type,
        hasOpenShift: shift != null,
      ),
    );
    if (!mounted) return;
    if (values == null) return;
    final quantity = double.tryParse(values[0]);
    final note = values[2].trim();
    final totalCost = double.tryParse(values[1]) ?? 0;
    final purchase = type == 'inventory_purchase';
    if (quantity == null ||
        quantity == 0 ||
        (!purchase && note.isEmpty) ||
        (purchase && (totalCost <= 0 || totalCost % 1 != 0))) {
      showActionMessage(
        context,
        purchase
            ? 'Revisa la cantidad y el costo de la compra.'
            : 'Revisa la cantidad y el motivo.',
        error: true,
      );
      return;
    }
    final payMode = values.length > 3 ? values[3] : 'SIN_CAJA';
    final registerCash = type == 'inventory_purchase' && payMode != 'SIN_CAJA';
    await widget.database.recordInventoryMovement(type, {
      'ingredient_id': ingredient.ingredientId,
      'quantity': quantity,
      'total_cost': totalCost,
      'reason': note,
      'loss_type': 'MERMA',
      'register_cash': registerCash,
      'payment_method': payMode == 'EFECTIVO' ? 'Efectivo' : 'Transferencia',
      'shift_id': registerCash ? shift!.shiftId : null,
    });
    await widget.sync.syncNow();
    if (mounted) {
      final status = type == 'inventory_purchase'
          ? registerCash
                ? 'Compra ingresada; el pago de ${cash(totalCost)} quedó como gasto en caja (${payMode == 'EFECTIVO' ? 'efectivo' : 'transferencia'}).'
                : 'Compra ingresada al inventario sin afectar la caja.'
          : 'Movimiento guardado.';
      showActionMessage(context, status);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Insumos')),
    body: StreamBuilder<List<CachedIngredient>>(
      stream: widget.database.watchIngredients(),
      builder: (context, s) {
        final items = s.data ?? const <CachedIngredient>[];
        if (items.isEmpty)
          return const EmptyCard('El administrador agregará los insumos.');
        return ListView.builder(
          padding: const EdgeInsets.all(12),
          itemCount: items.length,
          itemBuilder: (context, i) {
            final item = items[i];
            final low = item.quantity <= item.minimum;
            return Card(
              child: ListTile(
                leading: Icon(
                  low ? Icons.warning : Icons.inventory_2,
                  color: low ? Colors.red : green,
                ),
                title: Text(
                  item.name,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                isThreeLine: true,
                subtitle: Text(
                  'Disponible: ${item.quantity} ${item.unit}\n'
                  'Mínimo: ${item.minimum} ${item.unit}',
                ),
                trailing: widget.role == 'ADMIN' || widget.role == 'CAJERO'
                    ? PopupMenuButton<String>(
                        onSelected: (v) => movement(item, v),
                        itemBuilder: (_) => const [
                          PopupMenuItem(
                            value: 'inventory_purchase',
                            child: Text('Registrar compra'),
                          ),
                          PopupMenuItem(
                            value: 'inventory_loss',
                            child: Text('Registrar merma'),
                          ),
                          PopupMenuItem(
                            value: 'inventory_adjustment',
                            child: Text('Ajustar conteo'),
                          ),
                        ],
                      )
                    : null,
              ),
            );
          },
        );
      },
    ),
  );
}

class InventoryMovementDialog extends StatefulWidget {
  const InventoryMovementDialog({
    super.key,
    required this.ingredient,
    required this.type,
    required this.hasOpenShift,
  });

  final CachedIngredient ingredient;
  final String type;
  final bool hasOpenShift;

  @override
  State<InventoryMovementDialog> createState() =>
      _InventoryMovementDialogState();
}

class _InventoryMovementDialogState extends State<InventoryMovementDialog> {
  final quantity = TextEditingController();
  final cost = TextEditingController();
  final reason = TextEditingController();
  late String purchasePayment = widget.hasOpenShift ? 'EFECTIVO' : 'SIN_CAJA';

  @override
  void dispose() {
    quantity.dispose();
    cost.dispose();
    reason.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(
      widget.type == 'inventory_purchase'
          ? 'Registrar compra'
          : widget.type == 'inventory_loss'
          ? 'Registrar merma'
          : 'Ajustar conteo físico',
    ),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '${widget.ingredient.name} · actual '
            '${widget.ingredient.quantity} ${widget.ingredient.unit}',
          ),
          TextField(
            controller: quantity,
            keyboardType: const TextInputType.numberWithOptions(
              decimal: true,
              signed: true,
            ),
            decoration: InputDecoration(
              labelText: widget.type == 'inventory_adjustment'
                  ? 'Diferencia (+/-)'
                  : 'Cantidad',
            ),
          ),
          if (widget.type == 'inventory_purchase')
            TextField(
              controller: cost,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: 'Costo total de compra',
              ),
            ),
          if (widget.type == 'inventory_purchase') ...[
            const SizedBox(height: 8),
            DropdownButtonFormField<String>(
              value: purchasePayment,
              decoration: const InputDecoration(
                labelText: '¿Cómo se pagó esta compra?',
              ),
              items: [
                if (widget.hasOpenShift) ...[
                  const DropdownMenuItem(
                    value: 'EFECTIVO',
                    child: Text('Efectivo de este turno'),
                  ),
                  const DropdownMenuItem(
                    value: 'TRANSFERENCIA',
                    child: Text('Transferencia de este turno'),
                  ),
                ],
                const DropdownMenuItem(
                  value: 'SIN_CAJA',
                  child: Text('Pagada antes · no afecta esta caja'),
                ),
              ],
              onChanged: (value) =>
                  setState(() => purchasePayment = value ?? 'SIN_CAJA'),
            ),
            if (!widget.hasOpenShift)
              const Padding(
                padding: EdgeInsets.only(top: 6),
                child: Text(
                  'No hay turno abierto. Puedes registrar la entrada al inventario sin afectar caja.',
                  style: TextStyle(fontSize: 12, color: Colors.black54),
                ),
              ),
          ],
          if (widget.type != 'inventory_purchase')
            TextField(
              controller: reason,
              decoration: const InputDecoration(labelText: 'Motivo obligatorio'),
            ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Volver'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, [
          quantity.text,
          cost.text,
          reason.text,
          purchasePayment,
        ]),
        child: const Text('Guardar'),
      ),
    ],
  );
}

class AdminPage extends StatelessWidget {
  const AdminPage({
    super.key,
    required this.database,
    required this.api,
    required this.onRefresh,
  });
  final PosDatabase database;
  final ApiClient api;
  final Future<void> Function() onRefresh;
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Administración')),
    body: ListView(
      padding: const EdgeInsets.all(14),
      children: [
        const Card(
          child: Padding(
            padding: EdgeInsets.all(15),
            child: Text(
              'Solo ADMIN administra usuarios, productos, precios, costos y recetas. Los cambios requieren motivo y quedan auditados.',
            ),
          ),
        ),
        ListTileCard(
          title: 'Crear producto',
          subtitle: 'Nombre, categoría existente y precio',
          icon: Icons.add_box,
          onTap: () => productDialog(context, api, onRefresh),
        ),
        ListTileCard(
          title: 'Categorías de productos',
          subtitle: 'Crear categorías para organizar el catálogo',
          icon: Icons.category_outlined,
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => CategoryManagement(api: api)),
          ),
        ),
        ListTileCard(
          title: 'Editar o activar productos',
          subtitle: 'Cambiar precio y disponibilidad',
          icon: Icons.edit_note,
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => ProductManagement(
                api: api,
                database: database,
                onRefresh: onRefresh,
              ),
            ),
          ),
        ),
        ListTileCard(
          title: 'Vender insumos como productos',
          subtitle: 'Gaseosas y otros artículos por unidad',
          icon: Icons.sell_outlined,
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => SellableIngredientsPage(
                api: api,
                onRefresh: onRefresh,
              ),
            ),
          ),
        ),
        ListTileCard(
          title: 'Crear insumo',
          subtitle: 'Unidad, existencia, mínimo y costo',
          icon: Icons.inventory_2,
          onTap: () => ingredientDialog(context, api, onRefresh),
        ),
        ListTileCard(
          title: 'Recetas existentes',
          subtitle: 'Consultar ingredientes y editar cantidades',
          icon: Icons.menu_book_outlined,
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => RecipeListPage(database: database, api: api),
            ),
          ),
        ),
        ListTileCard(
          title: 'Asignar receta a producto',
          subtitle: 'Fijar insumos y cantidades por producto',
          icon: Icons.restaurant_menu,
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => RecipePage(database: database, api: api),
            ),
          ),
        ),
        ListTileCard(
          title: 'Crear cajero',
          subtitle: 'Usuario y PIN de 4 a 8 dígitos',
          icon: Icons.person_add,
          onTap: () => userDialog(context, api),
        ),
      ],
    ),
  );
}

class SellableIngredientsPage extends StatefulWidget {
  const SellableIngredientsPage({
    super.key,
    required this.api,
    required this.onRefresh,
  });
  final ApiClient api;
  final Future<void> Function() onRefresh;

  @override
  State<SellableIngredientsPage> createState() =>
      _SellableIngredientsPageState();
}

class _SellableIngredientsPageState extends State<SellableIngredientsPage> {
  late Future<List<Map<String, dynamic>>> ingredients =
      widget.api.sellableIngredients();

  void reload() => setState(() {
    ingredients = widget.api.sellableIngredients();
  });

  Future<void> create(Map<String, dynamic> ingredient) async {
    try {
      final categories = await widget.api.adminCategories();
      if (!mounted) return;
      if (categories.isEmpty) {
        showActionMessage(
          context,
          'Primero crea una categoría de producto.',
          error: true,
        );
        return;
      }
      final values = await showDialog<Map<String, Object?>>(
        context: context,
        builder: (_) => SellableIngredientProductDialog(
          ingredient: ingredient,
          categories: categories,
        ),
      );
      if (values == null || !mounted) return;
      await widget.api.createSellableIngredientProduct(
        ingredientId: ingredient['ingredient_id'].toString(),
        category: values['category'].toString(),
        price: (values['price'] as num).toInt(),
      );
      if (!mounted) return;
      reload();
      await widget.onRefresh();
      if (mounted) {
        showActionMessage(
          context,
          'Producto creado. Cada venta descontará 1 ${ingredient['unit']} de ${ingredient['ingredient_name']}.',
        );
      }
    } catch (error) {
      if (mounted) showActionMessage(context, error.toString(), error: true);
    }
  }

  Future<void> edit(Map<String, dynamic> ingredient) async {
    try {
      final categories = await widget.api.adminCategories();
      if (!mounted) return;
      final deleted = ingredient['deleted'] == 1 || ingredient['deleted'] == true;
      final product = <String, dynamic>{
        'id': ingredient['product_id'],
        'name': ingredient['product_name'],
        'category': ingredient['category'],
        'description': ingredient['description'] ?? '',
        'price': ingredient['price'] ?? 0,
        'active': deleted ? 1 : ingredient['active'],
      };
      final values = await showDialog<Map<String, Object?>>(
        context: context,
        builder: (_) => ProductEditDialog(
          product: product,
          categories: categories,
        ),
      );
      if (values == null || !mounted) return;
      await widget.api.createProduct(values);
      if (!mounted) return;
      reload();
      await widget.onRefresh();
      if (mounted) showActionMessage(context, 'Producto actualizado.');
    } catch (error) {
      if (mounted) showActionMessage(context, error.toString(), error: true);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Insumos vendibles'),
      actions: [
        IconButton(
          tooltip: 'Actualizar',
          onPressed: reload,
          icon: const Icon(Icons.refresh),
        ),
      ],
    ),
    body: FutureBuilder<List<Map<String, dynamic>>>(
      future: ingredients,
      builder: (context, state) {
        if (state.connectionState != ConnectionState.done) {
          return const Center(child: CircularProgressIndicator());
        }
        if (state.hasError) return EmptyCard(state.error.toString());
        final rows = state.data ?? const <Map<String, dynamic>>[];
        if (rows.isEmpty) return const EmptyCard('No hay insumos registrados.');
        return ListView(
          padding: const EdgeInsets.all(12),
          children: [
            const Card(
              child: ListTile(
                leading: Icon(Icons.info_outline, color: green),
                title: Text('Un producto por cada insumo vendible'),
                subtitle: Text(
                  'Para gaseosas y artículos por unidad. Su receta queda vinculada al mismo insumo del inventario; venderlo descuenta una unidad.',
                ),
              ),
            ),
            ...rows.map((ingredient) {
              final sellable = ingredient['unit'] == 'UNIDAD';
              final linked = ingredient['product_id'] != null;
              final deleted = ingredient['deleted'] == 1 ||
                  ingredient['deleted'] == true;
              final active = ingredient['active'] == 1 ||
                  ingredient['active'] == true;
              return Card(
                child: ListTile(
                  leading: Icon(
                    linked && !deleted ? Icons.shopping_bag : Icons.inventory_2,
                    color: linked && !deleted ? green : Colors.blueGrey,
                  ),
                  title: Text(ingredient['ingredient_name'].toString()),
                  subtitle: Text(
                    !sellable
                        ? '${ingredient['unit']} · Se utiliza en recetas'
                        : linked
                            ? '${ingredient['product_name']} · ${cash(ingredient['price'])} · ${deleted ? 'Producto eliminado' : active ? 'En catálogo' : 'Desactivado'}'
                            : 'Disponible: ${ingredient['quantity']} ${ingredient['unit']} · Aún no aparece en ventas',
                  ),
                  trailing: sellable
                      ? IconButton(
                          tooltip: linked
                              ? deleted
                                  ? 'Restaurar producto'
                                  : 'Editar producto'
                              : 'Crear producto de venta',
                          onPressed: () => linked
                              ? edit(ingredient)
                              : create(ingredient),
                          icon: Icon(
                            linked
                                ? deleted
                                    ? Icons.restore
                                    : Icons.edit
                                : Icons.add_shopping_cart,
                          ),
                        )
                      : null,
                ),
              );
            }),
          ],
        );
      },
    ),
  );
}

class SellableIngredientProductDialog extends StatefulWidget {
  const SellableIngredientProductDialog({
    super.key,
    required this.ingredient,
    required this.categories,
  });
  final Map<String, dynamic> ingredient;
  final List<Map<String, dynamic>> categories;

  @override
  State<SellableIngredientProductDialog> createState() =>
      _SellableIngredientProductDialogState();
}

class _SellableIngredientProductDialogState
    extends State<SellableIngredientProductDialog> {
  final price = TextEditingController();
  late String? category = widget.categories.first['name']?.toString();

  @override
  void dispose() {
    price.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Hacer vendible'),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.inventory_2, color: green),
          title: Text(widget.ingredient['ingredient_name'].toString()),
          subtitle: const Text('La receta consumirá 1 unidad del inventario.'),
        ),
        DropdownButtonFormField<String>(
          value: category,
          decoration: const InputDecoration(labelText: 'Categoría'),
          items: widget.categories
              .map((item) => item['name']?.toString() ?? '')
              .where((name) => name.isNotEmpty)
              .map((name) => DropdownMenuItem(value: name, child: Text(name)))
              .toList(),
          onChanged: (value) => setState(() => category = value),
        ),
        TextField(
          controller: price,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(labelText: 'Precio de venta'),
        ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancelar'),
      ),
      FilledButton(
        onPressed: () {
          final parsedPrice = int.tryParse(price.text.trim());
          if (category == null || parsedPrice == null || parsedPrice < 0) {
            showActionMessage(context, 'Elige categoría y precio.', error: true);
            return;
          }
          Navigator.pop(context, <String, Object?>{
            'category': category,
            'price': parsedPrice,
          });
        },
        child: const Text('Crear producto'),
      ),
    ],
  );
}

class ProductEditDialog extends StatefulWidget {
  const ProductEditDialog({
    super.key,
    required this.product,
    required this.categories,
  });

  final Map<String, dynamic>? product;
  final List<Map<String, dynamic>> categories;

  @override
  State<ProductEditDialog> createState() => _ProductEditDialogState();
}

class _ProductEditDialogState extends State<ProductEditDialog> {
  late final name = TextEditingController(
    text: widget.product?['name']?.toString() ?? '',
  );
  late final description = TextEditingController(
    text: widget.product?['description']?.toString() ?? '',
  );
  late final price = TextEditingController(
    text: widget.product?['price']?.toString() ?? '',
  );
  final reason = TextEditingController();
  late String? selectedCategory = widget.product?['category']?.toString() ??
      (widget.categories.isEmpty
          ? null
          : widget.categories.first['name']?.toString());

  bool get isNew => widget.product == null;

  List<String> get categoryNames {
    final names = widget.categories
        .map((row) => row['name']?.toString() ?? '')
        .where((name) => name.isNotEmpty)
        .toSet()
        .toList();
    final current = widget.product?['category']?.toString();
    if (current != null && current.isNotEmpty && !names.contains(current)) {
      names.add(current);
    }
    return names;
  }

  @override
  void dispose() {
    name.dispose();
    description.dispose();
    price.dispose();
    reason.dispose();
    super.dispose();
  }

  void save() {
    final parsedPrice = int.tryParse(price.text.trim());
    if (name.text.trim().isEmpty ||
        selectedCategory == null ||
        parsedPrice == null ||
        (!isNew && reason.text.trim().isEmpty)) {
      showActionMessage(
        context,
        isNew
            ? 'Completa el nombre, la categoría y un precio válido.'
            : 'Completa los datos y el motivo del cambio.',
        error: true,
      );
      return;
    }
    Navigator.pop(context, <String, Object?>{
      if (!isNew) 'id': widget.product?['id'],
      'name': name.text.trim(),
      'category': selectedCategory!,
      'description': isNew ? '' : description.text.trim(),
      'price': parsedPrice,
      'active': isNew
          ? true
          : widget.product?['active'] == true || widget.product?['active'] == 1,
      'reason': isNew ? 'Alta de producto' : reason.text.trim(),
    });
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(isNew ? 'Nuevo producto' : 'Editar producto'),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: name,
            decoration: const InputDecoration(labelText: 'Nombre'),
          ),
          DropdownButtonFormField<String>(
            value: categoryNames.contains(selectedCategory)
                ? selectedCategory
                : null,
            decoration: const InputDecoration(labelText: 'Categoría'),
            items: categoryNames
                .map((name) => DropdownMenuItem(value: name, child: Text(name)))
                .toList(),
            onChanged: (value) => setState(() => selectedCategory = value),
          ),
          if (!isNew)
            TextField(
              controller: description,
              decoration: const InputDecoration(labelText: 'Descripción'),
            ),
          TextField(
            controller: price,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: 'Precio'),
          ),
          if (!isNew)
            TextField(
              controller: reason,
              decoration: const InputDecoration(labelText: 'Motivo del cambio'),
            ),
          if (categoryNames.isEmpty)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text('Primero crea una categoría en Administración.'),
            ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancelar'),
      ),
      FilledButton(onPressed: save, child: const Text('Guardar')),
    ],
  );
}

class ProductManagement extends StatefulWidget {
  const ProductManagement({
    super.key,
    required this.api,
    required this.database,
    required this.onRefresh,
  });
  final ApiClient api;
  final PosDatabase database;
  final Future<void> Function() onRefresh;
  @override
  State<ProductManagement> createState() => _ProductManagementState();
}

class _ProductManagementState extends State<ProductManagement> {
  late Future<List<Map<String, dynamic>>> products = widget.api.adminProducts();

  void reload() => setState(() {
    products = widget.api.adminProducts();
  });

  Future<void> create() async {
    try {
      final choices = await widget.api.adminCategories();
      if (!mounted) return;
      if (choices.isEmpty) {
        showActionMessage(
          context,
          'Crea una categoría antes de agregar productos.',
          error: true,
        );
        return;
      }
      final values = await showDialog<Map<String, Object?>>(
        context: context,
        builder: (_) => ProductEditDialog(
          product: null,
          categories: choices,
        ),
      );
      if (values == null || !mounted) return;
      await widget.api.createProduct(values);
      if (!mounted) return;
      reload();
      await widget.onRefresh();
      if (mounted) showActionMessage(context, 'Producto creado.');
    } catch (error) {
      if (mounted) showActionMessage(context, error.toString(), error: true);
    }
  }

  Future<void> pause(Map<String, dynamic> product) async {
    final note = await textInputDialog(
      context,
      title: (product['active'] == 1 || product['active'] == true)
          ? 'Desactivar producto'
          : 'Activar producto',
      label: 'Motivo obligatorio',
      actionLabel: 'Confirmar',
    );
    if (note == null || note.isEmpty || !mounted) return;
    try {
      await widget.api.createProduct({
        'id': product['id'],
        'name': product['name'],
        'category': product['category'],
        'description': product['description'],
        'price': product['price'],
        'active': !(product['active'] == 1 || product['active'] == true),
        'reason': note,
      });
      if (!mounted) return;
      reload();
      await widget.onRefresh();
    } catch (e) {
      if (mounted) showActionMessage(context, e.toString(), error: true);
    }
  }

  Future<void> edit(Map<String, dynamic> product) async {
    try {
      final choices = await widget.api.adminCategories();
      if (!mounted) return;
      final values = await showDialog<Map<String, Object?>>(
        context: context,
        builder: (_) => ProductEditDialog(
          product: product,
          categories: choices,
        ),
      );
      if (values == null || !mounted) return;
      await widget.api.createProduct(values);
      if (!mounted) return;
      reload();
      await widget.onRefresh();
    } catch (e) {
      if (mounted) {
        showActionMessage(context, e.toString(), error: true);
      }
    }
  }

  Future<void> remove(Map<String, dynamic> product) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Eliminar producto'),
        content: Text(
          '¿Quieres eliminar “${product['name']}”? Desaparecerá de esta lista y del catálogo de ventas. Sus ventas y recetas históricas se conservarán.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Volver'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Eliminar'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await widget.api.deleteProduct(product['id'].toString());
      await widget.database.removeProductFromLocalCatalog(
        product['id'].toString(),
      );
      if (!mounted) return;
      reload();
      await widget.onRefresh();
      if (mounted) showActionMessage(context, 'Producto eliminado del catálogo.');
    } catch (error) {
      if (mounted) showActionMessage(context, error.toString(), error: true);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Productos'),
      actions: [
        IconButton(
          tooltip: 'Administrar categorías',
          onPressed: () async {
            await Navigator.push<void>(
              context,
              MaterialPageRoute(
                builder: (_) => CategoryManagement(api: widget.api),
              ),
            );
            if (mounted) reload();
          },
          icon: const Icon(Icons.category_outlined),
        ),
      ],
    ),
    body: FutureBuilder<List<Map<String, dynamic>>>(
      future: products,
      builder: (context, s) {
        if (s.connectionState != ConnectionState.done)
          return const Center(child: CircularProgressIndicator());
        if (s.hasError) return EmptyCard(s.error.toString());
        final rows = s.data ?? const <Map<String, dynamic>>[];
        return ListView.builder(
          padding: const EdgeInsets.all(12),
          itemCount: rows.length,
          itemBuilder: (context, i) {
            final product = rows[i];
            final active = product['active'] == 1 || product['active'] == true;
            return Card(
              child: ListTile(
                title: Text(product['name'].toString()),
                subtitle: Text(
                  '${product['category']} · ${cash(product['price'])} · ${active ? 'Activo' : 'Retirado del catálogo'}',
                ),
                trailing: PopupMenuButton<String>(
                  itemBuilder: (_) => [
                    const PopupMenuItem(value: 'edit', child: Text('Editar')),
                    const PopupMenuItem(
                      value: 'pause',
                      child: Text('Activar / desactivar'),
                    ),
                    const PopupMenuItem(
                      value: 'delete',
                      child: Text('Eliminar del catálogo'),
                    ),
                  ],
                  onSelected: (value) {
                    if (value == 'edit') {
                      edit(product);
                    } else if (value == 'delete') {
                      remove(product);
                    } else {
                      pause(product);
                    }
                  },
                ),
              ),
            );
          },
        );
      },
    ),
    floatingActionButton: FloatingActionButton.extended(
      onPressed: create,
      icon: const Icon(Icons.add),
      label: const Text('Nuevo producto'),
    ),
  );
}

class CategoryManagement extends StatefulWidget {
  const CategoryManagement({super.key, required this.api});
  final ApiClient api;

  @override
  State<CategoryManagement> createState() => _CategoryManagementState();
}

class _CategoryManagementState extends State<CategoryManagement> {
  late Future<List<Map<String, dynamic>>> categories =
      widget.api.adminCategories();

  void reload() => setState(() {
    categories = widget.api.adminCategories();
  });

  Future<void> create() async {
    final name = await textInputDialog(
      context,
      title: 'Nueva categoría',
      label: 'Nombre de la categoría',
    );
    if (name == null || name.trim().isEmpty || !mounted) return;
    try {
      await widget.api.createCategory(name.trim());
      if (!mounted) return;
      reload();
      showActionMessage(context, 'Categoría creada.');
    } catch (error) {
      if (mounted) showActionMessage(context, error.toString(), error: true);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Categorías')),
    body: FutureBuilder<List<Map<String, dynamic>>>(
      future: categories,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snapshot.hasError) return EmptyCard(snapshot.error.toString());
        final rows = snapshot.data ?? const <Map<String, dynamic>>[];
        if (rows.isEmpty) return const EmptyCard('No hay categorías creadas.');
        return ListView.builder(
          padding: const EdgeInsets.all(12),
          itemCount: rows.length,
          itemBuilder: (context, index) => Card(
            child: ListTile(
              leading: const Icon(Icons.category_outlined, color: green),
              title: Text(rows[index]['name'].toString()),
            ),
          ),
        );
      },
    ),
    floatingActionButton: FloatingActionButton.extended(
      onPressed: create,
      icon: const Icon(Icons.add),
      label: const Text('Nueva categoría'),
    ),
  );
}

class ModifierPage extends StatefulWidget {
  const ModifierPage({super.key, required this.database, required this.api});
  final PosDatabase database;
  final ApiClient api;
  @override
  State<ModifierPage> createState() => _ModifierPageState();
}

class _ModifierPageState extends State<ModifierPage> {
  final price = TextEditingController(text: '0');
  final selected = <String>{};
  String? selectedIngredientId;
  String? message;
  bool busy = false;
  @override
  void dispose() {
    price.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Adiciones desde inventario')),
    body: StreamBuilder<List<CachedIngredient>>(
      stream: widget.database.watchIngredients(),
      builder: (context, s) {
        final ingredients = s.data ?? const <CachedIngredient>[];
        return StreamBuilder<List<CachedProduct>>(
          stream: widget.database.watchCatalog(),
          builder: (context, productsSnapshot) {
            final products = productsSnapshot.data ?? const <CachedProduct>[];
            CachedIngredient? chosen;
            for (final item in ingredients) {
              if (item.ingredientId == selectedIngredientId) chosen = item;
            }
            return ListView(
              padding: const EdgeInsets.all(14),
              children: [
                const Text(
                  'Las adiciones se configuran desde insumos y descuentan esa existencia cuando se venden.',
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  value:
                      ingredients.any(
                        (item) => item.ingredientId == selectedIngredientId,
                      )
                      ? selectedIngredientId
                      : null,
                  decoration: const InputDecoration(
                    labelText: 'Insumo de la adición',
                    border: OutlineInputBorder(),
                  ),
                  items: ingredients
                      .map(
                        (item) => DropdownMenuItem(
                          value: item.ingredientId,
                          child: Text(
                            '${item.name} · ${item.quantity} ${item.unit} disponibles',
                          ),
                        ),
                      )
                      .toList(),
                  onChanged: (value) => setState(() {
                    selectedIngredientId = value;
                    message = null;
                  }),
                ),
                if (chosen != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      'Cada adición descuenta exactamente 1 ${chosen.unit} de ${chosen.name}.',
                    ),
                  ),
                TextField(
                  controller: price,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'Precio extra que paga el cliente',
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  'Disponible para estos productos',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                ...products.map(
                  (product) => CheckboxListTile(
                    value: selected.contains(product.productId),
                    title: Text(product.name),
                    onChanged: (value) => setState(
                      () => value == true
                          ? selected.add(product.productId)
                          : selected.remove(product.productId),
                    ),
                  ),
                ),
                if (message != null) Text(message!),
                FilledButton(
                  onPressed: busy
                      ? null
                      : () async {
                          final extraPrice = int.tryParse(price.text.trim());
                          if (chosen == null ||
                              extraPrice == null ||
                              extraPrice < 0 ||
                              selected.isEmpty) {
                            showActionMessage(
                              context,
                              'Elige un insumo, un precio y al menos un producto.',
                              error: true,
                            );
                            return;
                          }
                          setState(() => busy = true);
                          try {
                            await widget.api.saveModifier({
                              'name': chosen.name,
                              'price_extra': extraPrice,
                              'product_ids': selected.toList(),
                              'ingredients': [
                                {
                                  'ingredient_id': chosen.ingredientId,
                                  'quantity': 1,
                                },
                              ],
                              'reason':
                                  'Adición vinculada directamente al insumo ${chosen.name}',
                            });
                            await widget.database.cacheCatalog(
                              await widget.api.catalog(),
                            );
                            if (mounted) {
                              setState(
                                () => message =
                                    'Adición guardada desde inventario.',
                              );
                              showActionMessage(
                                context,
                                'Adición guardada desde inventario.',
                              );
                            }
                          } catch (e) {
                            if (mounted)
                              showActionMessage(
                                context,
                                e.toString(),
                                error: true,
                              );
                          } finally {
                            if (mounted) setState(() => busy = false);
                          }
                        },
                  child: Text(busy ? 'Guardando…' : 'Guardar adición'),
                ),
              ],
            );
          },
        );
      },
    ),
  );
}

Future<void> ingredientDialog(
  BuildContext context,
  ApiClient api,
  Future<void> Function() refresh,
) async {
  final values = await showDialog<Map<String, Object?>>(
    context: context,
    builder: (_) => const EntryDialog(
      title: 'Nuevo insumo',
      actionLabel: 'Guardar',
      fields: [
        EntryField('name', 'Nombre'),
        EntryField(
          'quantity',
          'Existencia inicial',
          initialValue: '0',
          keyboardType: TextInputType.number,
        ),
        EntryField(
          'minimum',
          'Stock mínimo',
          initialValue: '0',
          keyboardType: TextInputType.number,
        ),
        EntryField(
          'unit_cost',
          'Costo por unidad de medida',
          initialValue: '0',
          keyboardType: TextInputType.number,
        ),
        EntryField('reason', 'Motivo', initialValue: 'Existencia inicial'),
      ],
      choiceKey: 'unit',
      choiceLabel: 'Unidad',
      choices: ['UNIDAD', 'G', 'KG', 'ML', 'L'],
      initialChoice: 'UNIDAD',
    ),
  );
  if (values == null || !context.mounted) return;
  final ingredient = <String, Object?>{
    ...values,
    'quantity': double.tryParse(values['quantity']?.toString() ?? ''),
    'minimum': double.tryParse(values['minimum']?.toString() ?? ''),
    'unit_cost': double.tryParse(values['unit_cost']?.toString() ?? ''),
  };
  try {
    await api.createIngredient(ingredient);
    if (context.mounted) await refresh();
  } catch (e) {
    if (context.mounted) {
      showActionMessage(context, e.toString(), error: true);
    }
  }
}

class RecipeListPage extends StatefulWidget {
  const RecipeListPage({super.key, required this.database, required this.api});

  final PosDatabase database;
  final ApiClient api;

  @override
  State<RecipeListPage> createState() => _RecipeListPageState();
}

class _RecipeListPageState extends State<RecipeListPage> {
  late Future<List<Map<String, Object?>>> recipes = widget.database
      .recipeOverview();

  Future<void> openEditor(String productId) async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => RecipePage(
          database: widget.database,
          api: widget.api,
          initialProductId: productId,
        ),
      ),
    );
    if (mounted) {
      setState(() {
        recipes = widget.database.recipeOverview();
      });
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Recetas existentes'),
      actions: [
        IconButton(
          tooltip: 'Actualizar',
          onPressed: () => setState(() {
            recipes = widget.database.recipeOverview();
          }),
          icon: const Icon(Icons.refresh),
        ),
        IconButton(
          tooltip: 'Crear receta',
          onPressed: () =>
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) =>
                      RecipePage(database: widget.database, api: widget.api),
                ),
              ).then((_) {
                if (mounted) {
                  setState(() {
                    recipes = widget.database.recipeOverview();
                  });
                }
              }),
          icon: const Icon(Icons.add),
        ),
      ],
    ),
    body: FutureBuilder<List<Map<String, Object?>>>(
      future: recipes,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snapshot.hasError) return EmptyCard(snapshot.error.toString());
        final rows = snapshot.data ?? const <Map<String, Object?>>[];
        if (rows.isEmpty) {
          return EmptyCard(
            'Todavía no hay recetas guardadas. Usa + para asignar la primera.',
          );
        }
        return ListView(
          padding: const EdgeInsets.all(14),
          children: [
            Text(
              '${rows.length} recetas guardadas',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            ...rows.map((row) {
              final ingredients = (row['ingredients'] as List)
                  .whereType<Map<String, Object?>>()
                  .toList();
              final details = ingredients
                  .map(
                    (ingredient) =>
                        '• ${ingredient['quantity']} ${ingredient['unit']} ${ingredient['name']}',
                  )
                  .join('\n');
              return Card(
                child: ListTile(
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 8,
                  ),
                  leading: const CircleAvatar(
                    backgroundColor: Color(0xFFE7F3ED),
                    child: Icon(Icons.restaurant_menu, color: green),
                  ),
                  title: Text(
                    row['name'].toString(),
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  subtitle: Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text('${row['category']}\n$details'),
                  ),
                  isThreeLine: true,
                  trailing: const Icon(Icons.edit_outlined),
                  onTap: () => openEditor(row['product_id'].toString()),
                ),
              );
            }),
          ],
        );
      },
    ),
  );
}

class RecipePage extends StatefulWidget {
  const RecipePage({
    super.key,
    required this.database,
    required this.api,
    this.initialProductId,
  });
  final PosDatabase database;
  final ApiClient api;
  final String? initialProductId;
  @override
  State<RecipePage> createState() => _RecipePageState();
}

class _RecipePageState extends State<RecipePage> {
  late String? productId = widget.initialProductId;
  String? loadedRecipeFor;
  String? loadingRecipeFor;
  final Map<String, TextEditingController> amounts = {};
  final reason = TextEditingController();
  String? message;
  bool busy = false;

  Future<void> loadRecipe(
    String selectedProductId,
    List<CachedIngredient> ingredients,
  ) async {
    if (loadedRecipeFor == selectedProductId ||
        loadingRecipeFor == selectedProductId) {
      return;
    }
    loadingRecipeFor = selectedProductId;
    try {
      final saved = await widget.database.recipeForProduct(selectedProductId);
      if (!mounted || productId != selectedProductId) return;
      final quantities = {
        for (final row in saved) row.ingredientId: row.quantity,
      };
      for (final ingredient in ingredients) {
        final controller = amounts.putIfAbsent(
          ingredient.ingredientId,
          TextEditingController.new,
        );
        final quantity = quantities[ingredient.ingredientId];
        controller.text = quantity == null ? '' : quantity.toString();
      }
      setState(() {
        loadedRecipeFor = selectedProductId;
        reason.text = saved.isEmpty
            ? 'Configuración inicial'
            : 'Actualización de receta';
        message = saved.isEmpty
            ? 'Este producto no tiene receta. Agrega insumos para crearla.'
            : 'Receta cargada. Edita las cantidades o deja vacío lo que quieras quitar.';
      });
    } catch (error) {
      if (mounted) {
        setState(() => message = 'No se pudo cargar la receta.');
        showActionMessage(
          context,
          'No se pudo cargar la receta: $error',
          error: true,
        );
      }
    } finally {
      if (loadingRecipeFor == selectedProductId) loadingRecipeFor = null;
    }
  }

  @override
  void dispose() {
    for (final c in amounts.values) {
      c.dispose();
    }
    reason.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Receta del producto')),
    body: StreamBuilder<List<CachedProduct>>(
      stream: widget.database.watchCatalog(),
      builder: (context, p) {
        final products = p.data ?? const <CachedProduct>[];
        return StreamBuilder<List<CachedIngredient>>(
          stream: widget.database.watchIngredients(),
          builder: (context, i) {
            final ingredients = i.data ?? const <CachedIngredient>[];
            if (products.isEmpty || ingredients.isEmpty)
              return const EmptyCard(
                'Primero crea productos e insumos para asignar recetas.',
              );
            productId ??= products.first.productId;
            final selectedProductId = productId!;
            if (loadedRecipeFor != selectedProductId &&
                loadingRecipeFor != selectedProductId) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) loadRecipe(selectedProductId, ingredients);
              });
            }
            return ListView(
              padding: const EdgeInsets.all(14),
              children: [
                DropdownButtonFormField<String>(
                  value: productId,
                  decoration: const InputDecoration(
                    labelText: 'Producto',
                    border: OutlineInputBorder(),
                  ),
                  items: products
                      .map(
                        (v) => DropdownMenuItem(
                          value: v.productId,
                          child: Text(v.name),
                        ),
                      )
                      .toList(),
                  onChanged: (v) {
                    if (v == null) return;
                    setState(() {
                      productId = v;
                      loadedRecipeFor = null;
                      message = null;
                      reason.clear();
                    });
                    loadRecipe(v, ingredients);
                  },
                ),
                const SizedBox(height: 14),
                Text(
                  'Cantidad de cada insumo por unidad de producto',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                ...ingredients.map((item) {
                  amounts.putIfAbsent(
                    item.ingredientId,
                    TextEditingController.new,
                  );
                  return Card(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: TextField(
                        controller: amounts[item.ingredientId],
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        decoration: InputDecoration(
                          labelText: item.name + ' (' + item.unit + ')',
                          hintText: 'Cantidad consumida',
                        ),
                      ),
                    ),
                  );
                }),
                TextField(
                  controller: reason,
                  decoration: const InputDecoration(
                    labelText: 'Motivo de la receta',
                  ),
                ),
                if (message != null)
                  Text(message!, style: const TextStyle(color: green)),
                const SizedBox(height: 10),
                FilledButton(
                  onPressed: busy
                      ? null
                      : () async {
                          final rows = ingredients
                              .map((ingredient) {
                                final text =
                                    amounts[ingredient.ingredientId]?.text
                                        .trim() ??
                                    '';
                                final quantity = double.tryParse(text);
                                if (quantity == null || quantity <= 0) {
                                  return null;
                                }
                                return <String, Object?>{
                                  'ingredient_id': ingredient.ingredientId,
                                  'quantity': quantity,
                                };
                              })
                              .whereType<Map<String, Object?>>()
                              .toList();
                          if (rows.isEmpty) {
                            setState(
                              () => message = 'Agrega por lo menos un insumo.',
                            );
                            showActionMessage(
                              context,
                              'Agrega por lo menos un insumo.',
                              error: true,
                            );
                            return;
                          }
                          setState(() => busy = true);
                          try {
                            await widget.api.saveRecipe({
                              'product_id': selectedProductId,
                              'ingredients': rows,
                              'reason': reason.text,
                            });
                            await widget.database.replaceCachedRecipe(
                              selectedProductId,
                              rows,
                            );
                            if (mounted)
                              showActionMessage(context, 'Receta guardada.');
                          } catch (e) {
                            if (mounted) {
                              setState(
                                () => message = 'No se pudo guardar la receta.',
                              );
                              showActionMessage(
                                context,
                                e.toString(),
                                error: true,
                              );
                            }
                          } finally {
                            if (mounted) setState(() => busy = false);
                          }
                        },
                  child: Text(busy ? 'Guardando…' : 'Guardar receta'),
                ),
              ],
            );
          },
        );
      },
    ),
  );
}

Future<void> productDialog(
  BuildContext context,
  ApiClient api,
  Future<void> Function() refresh,
) async {
  try {
    final categories = await api.adminCategories();
    if (!context.mounted) return;
    if (categories.isEmpty) {
      showActionMessage(
        context,
        'Crea una categoría antes de agregar productos.',
        error: true,
      );
      return;
    }
    final product = await showDialog<Map<String, Object?>>(
      context: context,
      builder: (_) => ProductEditDialog(
        product: null,
        categories: categories,
      ),
    );
    if (product == null || !context.mounted) return;
    await api.createProduct(product);
    if (context.mounted) await refresh();
  } catch (e) {
    if (context.mounted) {
      showActionMessage(context, e.toString(), error: true);
    }
  }
}

Future<void> userDialog(BuildContext context, ApiClient api) async {
  final values = await showDialog<Map<String, Object?>>(
    context: context,
    builder: (_) => const EntryDialog(
      title: 'Crear cajero',
      actionLabel: 'Crear',
      fields: [
        EntryField('name', 'Usuario'),
        EntryField(
          'pin',
          'PIN (4-8 números)',
          keyboardType: TextInputType.number,
          obscureText: true,
        ),
      ],
    ),
  );
  if (values == null || !context.mounted) return;
  try {
    await api.createUser({...values, 'role': 'CAJERO'});
  } catch (e) {
    if (context.mounted) {
      showActionMessage(context, e.toString(), error: true);
    }
  }
}

class ManualSale extends StatefulWidget {
  const ManualSale({super.key, required this.database, required this.sync});
  final PosDatabase database;
  final SyncCoordinator sync;

  @override
  State<ManualSale> createState() => _ManualSaleState();
}

class _ManualSaleState extends State<ManualSale> {
  final amountController = TextEditingController();
  String payment = 'Efectivo';
  bool delivery = false;
  bool busy = false;
  String? message;

  @override
  void dispose() {
    amountController.dispose();
    super.dispose();
  }

  Future<void> save() async {
    final amount = int.tryParse(amountController.text.trim());
    if (amount == null || amount < 1) {
      setState(() => message = 'Escribe un monto válido mayor que cero.');
      return;
    }
    final shift = await widget.database.getOpenShift();
    if (!mounted) return;
    if (shift == null) {
      setState(() => message = 'Abre caja antes de registrar una venta.');
      return;
    }
    final cashAmount = payment == 'Efectivo' ? amount : 0;
    setState(() {
      busy = true;
      message = null;
    });
    try {
      final id = await widget.database.recordManualSale(
        shiftId: shift.shiftId,
        amount: amount,
        cash: cashAmount,
        transfer: amount - cashAmount,
        source: 'LOCAL',
        modality: delivery ? 'DOMICILIO' : 'LOCAL',
      );
      try {
        await widget.sync.syncNow();
        final event = await widget.database.syncEvent(id);
        if (!mounted) return;
        setState(
          () => message = event?.syncedAt != null
              ? 'Venta registrada y sincronizada.'
              : 'Venta guardada en el teléfono; queda pendiente de sincronizar.',
        );
      } catch (_) {
        if (mounted) {
          setState(
            () => message =
                'Venta guardada en el teléfono; queda pendiente de sincronizar.',
          );
        }
      }
      amountController.clear();
    } catch (error) {
      if (mounted) setState(() => message = error.toString());
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Registrar venta')),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        TextField(
          controller: amountController,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(
            labelText: 'Monto de la venta',
            prefixText: '\$ ',
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 14),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Fue domicilio'),
          value: delivery,
          onChanged: busy ? null : (value) => setState(() => delivery = value),
        ),
        DropdownButtonFormField<String>(
          value: payment,
          decoration: const InputDecoration(
            labelText: 'Forma de pago',
            border: OutlineInputBorder(),
          ),
          items: const [
            DropdownMenuItem(value: 'Efectivo', child: Text('Efectivo')),
            DropdownMenuItem(
              value: 'Transferencia',
              child: Text('Transferencia'),
            ),
          ],
          onChanged: busy
              ? null
              : (value) => setState(() => payment = value ?? 'Efectivo'),
        ),
        const SizedBox(height: 14),
        const Card(
          child: Padding(
            padding: EdgeInsets.all(12),
            child: Text(
              'Registro simple de venta confirmada. No incluye productos ni descuenta recetas del inventario.',
            ),
          ),
        ),
        if (message != null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(message!),
          ),
        const SizedBox(height: 8),
        FilledButton.icon(
          onPressed: busy ? null : save,
          icon: const Icon(Icons.check_circle_outline),
          label: Text(busy ? 'Guardando…' : 'Guardar venta'),
        ),
      ],
    ),
  );
}

class Reports extends StatefulWidget {
  const Reports({
    super.key,
    required this.api,
    required this.database,
    required this.sync,
    required this.role,
  });
  final ApiClient api;
  final PosDatabase database;
  final SyncCoordinator sync;
  final String role;
  @override
  State<Reports> createState() => _ReportsState();
}

class _ReportsState extends State<Reports> {
  late DateTime start = DateTime.now().subtract(const Duration(days: 6));
  late DateTime end = DateTime.now();
  String day(DateTime value) =>
      '${value.year.toString().padLeft(4, '0')}-${value.month.toString().padLeft(2, '0')}-${value.day.toString().padLeft(2, '0')}';
  Future<void> chooseRange() async {
    final range = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2020),
      lastDate: DateTime.now().add(const Duration(days: 1)),
      initialDateRange: DateTimeRange(start: start, end: end),
    );
    if (range != null)
      setState(() {
        start = range.start;
        end = range.end;
      });
  }

  Widget buildCashierTurn() => FutureBuilder<Map<String, dynamic>>(
    future: dashboardWithOfflineCache(widget.api, widget.database),
    builder: (context, s) {
      if (s.connectionState != ConnectionState.done) {
        return const Center(child: CircularProgressIndicator());
      }
      if (s.hasError) return EmptyCard(s.error.toString());
      final data = s.data ?? const <String, dynamic>{};
      final shift = data['open_shift'] as Map<String, dynamic>?;
      final open = shift != null;
      return ListView(
        padding: const EdgeInsets.all(14),
        children: [
          Card(
            child: ListTile(
              leading: Icon(
                open ? Icons.lock_open : Icons.lock_outline,
                color: open ? green : orange,
              ),
              title: Text(open ? 'Turno abierto' : 'No hay turno abierto'),
              subtitle: Text(
                open
                    ? 'Puedes registrar ventas en la caja compartida.'
                    : 'Solicita al administrador que abra el turno.',
              ),
            ),
          ),
          Card(
            child: ListTile(
              leading: const Icon(Icons.receipt_long, color: green),
              title: const Text('Historial de ventas'),
              subtitle: const Text('Consultar y eliminar ventas registradas'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () async {
                await Navigator.push<void>(
                  context,
                  MaterialPageRoute(
                    builder: (_) => DeliveredSales(
                      api: widget.api,
                      database: widget.database,
                    ),
                  ),
                );
                if (mounted) setState(() {});
              },
            ),
          ),
        ],
      );
    },
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Ventas'),
      actions: [
        IconButton(
          tooltip: 'Registrar venta',
          onPressed: () async {
            await Navigator.push<void>(
              context,
              MaterialPageRoute(
                builder: (_) => Sale(
                  database: widget.database,
                  sync: widget.sync,
                  api: widget.api,
                  onSaleSaved: () async {
                    if (mounted) setState(() {});
                  },
                ),
              ),
            );
            if (mounted) setState(() {});
          },
          icon: const Icon(Icons.add_circle_outline),
        ),
        if (widget.role == 'ADMIN') IconButton(
          onPressed: chooseRange,
          tooltip: 'Filtrar fechas',
          icon: const Icon(Icons.date_range),
        ),
      ],
    ),
    body: widget.role != 'ADMIN' ? buildCashierTurn() : FutureBuilder<Map<String, dynamic>>(
      future: reportsWithOfflineCache(
        api: widget.api,
        database: widget.database,
        start: day(start),
        end: day(end),
      ),
      builder: (context, s) {
        if (s.connectionState != ConnectionState.done)
          return const Center(child: CircularProgressIndicator());
        if (s.hasError) return EmptyCard(s.error.toString());
        final data = s.data ?? const {};
        final summary = data['summary'] as Map<String, dynamic>? ?? const {};
        final products = data['products'] as List<dynamic>? ?? const [];
        final hours = data['peak_hours'] as List<dynamic>? ?? const [];
        final closures = data['closures'] as Map<String, dynamic>? ?? const {};
        return ListView(
          padding: const EdgeInsets.all(14),
          children: [
            if (data['_offline'] == true)
              const Card(
                color: Color(0xFFFFF1E8),
                child: ListTile(
                  leading: Icon(Icons.cloud_off, color: orange),
                  title: Text('Reporte calculado con datos locales'),
                  subtitle: Text('Incluye operaciones pendientes de este teléfono. Los datos recibidos de otros dispositivos pueden estar desactualizados.'),
                ),
              ),
            if (_asNum(data['_pending_count']) > 0)
              Card(
                color: const Color(0xFFFFF7E8),
                child: ListTile(
                  leading: const Icon(Icons.sync, color: orange),
                  title: const Text('Incluye operaciones locales'),
                  subtitle: Text(
                    '${data['_pending_count']} operaciones aún por sincronizar.',
                  ),
                ),
              ),
            Text(
              '${day(start)} a ${day(end)}',
              style: Theme.of(
                context,
              ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800),
            ),
            Card(
              child: ListTile(
                leading: const Icon(Icons.receipt_long, color: green),
                title: const Text('Historial de ventas'),
                subtitle: const Text('Ventas confirmadas'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () async {
                  await Navigator.push<void>(
                    context,
                    MaterialPageRoute(
                      builder: (_) => DeliveredSales(
                        api: widget.api,
                        database: widget.database,
                      ),
                    ),
                  );
                  if (mounted) setState(() {});
                },
              ),
            ),
            GridView.count(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              crossAxisCount: 2,
              childAspectRatio: 1.45,
              children: [
                Metric(
                  title: 'Ingresos',
                  value: cash(summary['ingresos']),
                  icon: Icons.payments,
                  color: green,
                ),
                Metric(
                  title: 'Costo de venta',
                  value: cash(summary['costo']),
                  icon: Icons.inventory,
                  color: orange,
                ),
                Metric(
                  title: 'Gastos',
                  value: cash(summary['gastos']),
                  icon: Icons.money_off,
                  color: Colors.red,
                ),
                Metric(
                  title: 'Utilidad neta',
                  value: cash(summary['utilidad_neta']),
                  icon: Icons.trending_up,
                  color: green,
                ),
              ],
            ),
            Card(
              child: ListTile(
                title: const Text('Efectivo'),
                trailing: Text(cash(summary['efectivo'])),
              ),
            ),
            Card(
              child: ListTile(
                title: const Text('Transferencias'),
                trailing: Text(cash(summary['transferencia'])),
              ),
            ),
            Card(
              child: ListTile(
                title: const Text('Ticket promedio'),
                subtitle: Text('${summary['tickets'] ?? 0} transacciones'),
                trailing: Text(cash(summary['ticket_promedio'])),
              ),
            ),
            const SizedBox(height: 10),
            Text(
              'Productos más vendidos',
              style: Theme.of(
                context,
              ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800),
            ),
            ...products.map((v) {
              final row = v as Map<String, dynamic>;
              return Card(
                child: ListTile(
                  title: Text(row['producto'].toString()),
                  subtitle: Text(
                    '${row['unidades']} unidades · margen bruto ${cash((num.tryParse(row['ventas'].toString()) ?? 0) - (num.tryParse(row['costo'].toString()) ?? 0))}',
                  ),
                  trailing: Text(cash(row['ventas'])),
                ),
              );
            }),
            const SizedBox(height: 8),
            Text(
              'Horas de mayor movimiento',
              style: Theme.of(
                context,
              ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800),
            ),
            ...hours.map((v) {
              final row = v as Map<String, dynamic>;
              return Card(
                child: ListTile(
                  leading: const Icon(Icons.schedule, color: orange),
                  title: Text('${row['hora']}:00'),
                  trailing: Text('${row['ventas']} ventas'),
                ),
              );
            }),
            Card(
              child: ListTile(
                leading: const Icon(Icons.fact_check, color: green),
                title: Text('${closures['cierres'] ?? 0} cierres de caja'),
                subtitle: Text(
                  '${closures['faltantes'] ?? 0} faltantes · ${closures['sobrantes'] ?? 0} sobrantes',
                ),
                trailing: Text('Dif. ${cash(closures['diferencia_efectivo'])}'),
              ),
            ),
          ],
        );
      },
    ),
  );
}

class StatisticsDashboard extends StatefulWidget {
  const StatisticsDashboard({super.key, required this.api, required this.database});
  final ApiClient api;
  final PosDatabase database;

  @override
  State<StatisticsDashboard> createState() => _StatisticsDashboardState();
}

class _StatisticsDashboardState extends State<StatisticsDashboard> {
  String bucket = 'daily';
  DateTime selectedDate = DateTime.now();
  late Future<Map<String, dynamic>> snapshot;

  @override
  void initState() {
    super.initState();
    snapshot = load();
  }

  String fmt(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  String get selectedPeriodLabel {
    const months = ['enero', 'febrero', 'marzo', 'abril', 'mayo', 'junio', 'julio', 'agosto', 'septiembre', 'octubre', 'noviembre', 'diciembre'];
    if (bucket == 'yearly') return '${selectedDate.year}';
    if (bucket == 'monthly') return '${months[selectedDate.month - 1]} ${selectedDate.year}';
    if (bucket == 'weekly') {
      final monday = selectedDate.subtract(Duration(days: selectedDate.weekday - 1));
      return '${fmt(monday)} – ${fmt(monday.add(const Duration(days: 6)))}';
    }
    return fmt(selectedDate);
  }

  Future<void> chooseDate() async {
    final chosen = await showDatePicker(
      context: context,
      initialDate: selectedDate,
      firstDate: DateTime(2020),
      lastDate: DateTime.now(),
      helpText: bucket == 'monthly'
          ? 'Elige un día del mes'
          : bucket == 'yearly'
              ? 'Elige un día del año'
          : bucket == 'weekly'
              ? 'Elige un día de la semana'
              : 'Elige un día',
    );
    if (chosen == null || !mounted) return;
    setState(() {
      selectedDate = DateTime(chosen.year, chosen.month, chosen.day);
      snapshot = load();
    });
  }

  Future<Map<String, dynamic>> load() async {
    late DateTime start, end, previousStart, previousEnd;
    if (bucket == 'yearly') {
      start = DateTime(selectedDate.year, 1, 1);
      end = DateTime(selectedDate.year, 12, 31);
      previousStart = DateTime(selectedDate.year - 1, 1, 1);
      previousEnd = DateTime(selectedDate.year - 1, 12, 31);
    } else if (bucket == 'weekly') {
      start = selectedDate.subtract(Duration(days: selectedDate.weekday - 1));
      end = start.add(const Duration(days: 6));
      previousStart = start.subtract(const Duration(days: 7));
      previousEnd = start.subtract(const Duration(days: 1));
    } else if (bucket == 'monthly') {
      start = DateTime(selectedDate.year, selectedDate.month, 1);
      end = DateTime(selectedDate.year, selectedDate.month + 1, 0);
      previousStart = DateTime(selectedDate.year, selectedDate.month - 1, 1);
      previousEnd = start.subtract(const Duration(days: 1));
    } else {
      start = DateTime(selectedDate.year, selectedDate.month, selectedDate.day);
      end = start;
      previousStart = start.subtract(const Duration(days: 1));
      previousEnd = previousStart;
    }
    final trendBucket = bucket == 'daily'
        ? 'hourly'
        : bucket == 'yearly'
            ? 'monthly'
            : 'daily';
    final data = await Future.wait([
      reportsWithOfflineCache(api: widget.api, database: widget.database,
          start: fmt(start), end: fmt(end), bucket: trendBucket),
      reportsWithOfflineCache(api: widget.api, database: widget.database,
          start: fmt(previousStart), end: fmt(previousEnd), bucket: trendBucket),
    ]);
    return {'current': data[0], 'previous': data[1]};
  }

  List<Map<String, dynamic>> rows(Map<String, dynamic> report, String key) =>
      (report[key] as List? ?? const []).whereType<Map>()
          .map((row) => Map<String, dynamic>.from(row)).toList();

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Estadísticas'), actions: [
      IconButton(tooltip: 'Actualizar', onPressed: () => setState(() => snapshot = load()), icon: const Icon(Icons.refresh)),
    ]),
    body: FutureBuilder<Map<String, dynamic>>(
      future: snapshot,
      builder: (context, state) {
        if (state.connectionState != ConnectionState.done) return const Center(child: CircularProgressIndicator());
        if (state.hasError) return EmptyCard(state.error.toString());
        final data = state.data ?? const <String, dynamic>{};
        final current = data['current'] as Map<String, dynamic>? ?? const {};
        final previous = data['previous'] as Map<String, dynamic>? ?? const {};
        final summary = current['summary'] as Map<String, dynamic>? ?? const {};
        final oldSummary = previous['summary'] as Map<String, dynamic>? ?? const {};
        final total = _asNum(summary['ingresos']);
        final oldTotal = _asNum(oldSummary['ingresos']);
        final change = oldTotal == 0 ? null : (total - oldTotal) / oldTotal * 100;
        final coverage = _asNum(current['cost_coverage_pct']).toInt();
        final purchases = current['inventory_purchases'] as Map? ?? const {};
        return ListView(padding: const EdgeInsets.all(14), children: [
          SegmentedButton<String>(
            segments: const [ButtonSegment(value: 'daily', label: Text('Día')), ButtonSegment(value: 'weekly', label: Text('Semana')), ButtonSegment(value: 'monthly', label: Text('Mes')), ButtonSegment(value: 'yearly', label: Text('Año'))],
            selected: {bucket},
            onSelectionChanged: (value) => setState(() { bucket = value.first; snapshot = load(); }),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: OutlinedButton.icon(
              onPressed: chooseDate,
              icon: const Icon(Icons.calendar_month),
              label: Text(selectedPeriodLabel),
            ),
          ),
          if (current['_offline'] == true || previous['_offline'] == true)
            const Card(color: Color(0xFFFFF1E8), child: ListTile(leading: Icon(Icons.cloud_off, color: orange), title: Text('Datos guardados en el teléfono'), subtitle: Text('Algunas ventas de otros dispositivos pueden faltar hasta recuperar internet.'))),
          if (_asNum(current['_pending_count']) > 0)
            Card(color: const Color(0xFFFFF7E8), child: ListTile(leading: const Icon(Icons.sync, color: orange), title: const Text('Incluye operaciones locales'), subtitle: Text('${current['_pending_count']} operaciones pendientes de sincronizar.'))),
          Text('Comparación con el período anterior', style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
          GridView.count(shrinkWrap: true, physics: const NeverScrollableScrollPhysics(), crossAxisCount: 2, childAspectRatio: 1.55, crossAxisSpacing: 8, mainAxisSpacing: 8, children: [
            Metric(title: 'Ingresos', value: cash(total), icon: Icons.payments, color: green),
            Metric(title: 'Variación', value: change == null ? 'Sin base' : '${change >= 0 ? '+' : ''}${change.toStringAsFixed(1)}%', icon: change != null && change < 0 ? Icons.trending_down : Icons.trending_up, color: change != null && change < 0 ? orange : green),
            Metric(title: 'Ventas', value: '${summary['tickets'] ?? 0}', icon: Icons.receipt_long, color: Colors.blue),
            Metric(title: 'Ticket promedio', value: cash(summary['ticket_promedio']), icon: Icons.shopping_bag_outlined, color: green),
          ]),
          StatisticsChartCard(title: bucket == 'daily' ? 'Ventas por hora' : bucket == 'yearly' ? 'Ventas por mes' : 'Evolución de ventas', subtitle: bucket == 'daily' ? 'Ingresos durante el día seleccionado' : bucket == 'yearly' ? 'Ingresos de cada mes del año seleccionado' : 'Ingresos por día del período seleccionado', data: rows(current, 'sales_trend'), labelKey: 'bucket', valueKey: 'total', color: green, money: true),
          StatisticsChartCard(title: 'Ventas por día de la semana', subtitle: 'Días con mayor movimiento', data: rows(current, 'peak_weekdays'), labelKey: 'weekday', valueKey: 'tickets', color: Colors.blue),
          StatisticsChartCard(title: 'Horas pico', subtitle: 'Ventas registradas por hora', data: rows(current, 'peak_hours'), labelKey: 'hora', valueKey: 'ventas', color: orange),
          StatisticsRankingCard(title: 'Productos más vendidos', data: rows(current, 'products').take(8).toList(), labelKey: 'producto', valueKey: 'unidades'),
          StatisticsRankingCard(title: 'Productos con menos ventas', data: rows(current, 'products_slowest'), labelKey: 'product', valueKey: 'units'),
          StatisticsRankingCard(title: 'Categorías más vendidas', data: rows(current, 'categories'), labelKey: 'category', valueKey: 'units'),
          StatisticsBreakdownCard(title: 'Ventas por método de pago', data: rows(current, 'payment_methods'), labelKey: 'method', valueKey: 'total', money: true),
          StatisticsBreakdownCard(title: 'Domicilios', data: rows(current, 'delivery_modes'), labelKey: 'modality', valueKey: 'tickets', labels: const {'DOMICILIO': 'Con domicilio', 'SIN_DOMICILIO': 'Sin domicilio'}),
          Text('Gastos, compras y utilidad', style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
          GridView.count(shrinkWrap: true, physics: const NeverScrollableScrollPhysics(), crossAxisCount: 2, childAspectRatio: 1.55, crossAxisSpacing: 8, mainAxisSpacing: 8, children: [
            Metric(title: 'Gastos operativos', value: cash(summary['gastos']), icon: Icons.money_off, color: orange),
            Metric(title: 'Compras inventario', value: cash(purchases['total']), icon: Icons.inventory_2, color: Colors.blue),
            Metric(title: 'Costo de venta', value: cash(summary['costo']), icon: Icons.receipt, color: orange),
            Metric(title: 'Utilidad estimada', value: cash(summary['utilidad_neta']), icon: Icons.trending_up, color: green),
          ]),
          StatisticsBreakdownCard(title: 'Gastos operativos por pago', data: rows(current, 'expenses_by_payment'), labelKey: 'method', valueKey: 'total', money: true),
          Card(child: ListTile(leading: Icon(coverage >= 100 ? Icons.verified : Icons.info_outline, color: coverage >= 100 ? green : orange), title: Text('Costos registrados en $coverage% de las ventas'), subtitle: const Text('La utilidad es estimada y mejora cuando se completan costos de insumos y recetas.'))),
        ]);
      },
    ),
  );
}

class StatisticsChartCard extends StatelessWidget {
  const StatisticsChartCard({super.key, required this.title, required this.subtitle, required this.data, required this.labelKey, required this.valueKey, required this.color, this.money = false});
  final String title, subtitle, labelKey, valueKey;
  final List<Map<String, dynamic>> data;
  final Color color;
  final bool money;

  String label(Object? value) {
    final text = value?.toString() ?? '';
    if (labelKey == 'hora' ||
        (labelKey == 'bucket' && RegExp(r'^\d{2}$').hasMatch(text))) {
      return '${text.padLeft(2, '0')}:00';
    }
    if (labelKey == 'weekday') {
      const names = ['Do', 'Lu', 'Ma', 'Mi', 'Ju', 'Vi', 'Sa'];
      final day = int.tryParse(text);
      return day != null && day >= 0 && day < names.length ? names[day] : text;
    }
    if (text.length == 10) {
      const months = ['ene', 'feb', 'mar', 'abr', 'may', 'jun', 'jul', 'ago', 'sep', 'oct', 'nov', 'dic'];
      final month = int.tryParse(text.substring(5, 7));
      final day = text.substring(8);
      return month != null && month >= 1 && month <= 12
          ? '$day ${months[month - 1]}'
          : day;
    }
    if (text.contains('-W')) return 'Sem ${text.split('-W').last}';
    if (text.length == 7) {
      const months = ['ene', 'feb', 'mar', 'abr', 'may', 'jun', 'jul', 'ago', 'sep', 'oct', 'nov', 'dic'];
      final month = int.tryParse(text.substring(5, 7));
      return month != null && month >= 1 && month <= 12
          ? months[month - 1]
          : text.substring(5);
    }
    return text;
  }

  String compactValue(Object? value) {
    final number = _asNum(value).toDouble();
    if (!money) return number.toStringAsFixed(0);
    if (number >= 1000000) return '\$${(number / 1000000).toStringAsFixed(1)}M';
    if (number >= 100000) return '\$${(number / 1000).toStringAsFixed(0)}k';
    if (number >= 1000) return '\$${(number / 1000).toStringAsFixed(1)}k';
    return '\$${number.toStringAsFixed(0)}';
  }

  String axisDescription() {
    final x = labelKey == 'weekday'
        ? 'día de la semana'
        : labelKey == 'hora' ||
                (labelKey == 'bucket' &&
                    data.any((row) => RegExp(r'^\d{2}$').hasMatch(row['bucket']?.toString() ?? '')))
            ? 'hora del día'
            : labelKey == 'bucket' &&
                    data.any((row) => (row['bucket']?.toString() ?? '').length == 7)
                ? 'mes del año'
                : 'fecha';
    final y = money ? 'ingresos en pesos' : 'cantidad de ventas';
    return 'Cada barra: $x · altura: $y';
  }

  @override
  Widget build(BuildContext context) {
    final visible = data.where((row) => _asNum(row[valueKey]) > 0).toList();
    final maximum = visible.isEmpty
        ? 0
        : visible.map((row) => _asNum(row[valueKey])).reduce((a, b) => a > b ? a : b);
    final maximumLabel = money ? cash(maximum) : '${maximum.toStringAsFixed(0)} ventas';
    return Card(child: Padding(padding: const EdgeInsets.all(14), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(title, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
      Text(subtitle, style: const TextStyle(color: Colors.black54, fontSize: 12)),
      if (visible.isEmpty) const SizedBox(height: 120, child: Center(child: Text('Sin datos para este período')))
      else ...[
        SizedBox(height: 160, width: double.infinity, child: CustomPaint(painter: _StatisticsBarPainter(values: visible.map((row) => _asNum(row[valueKey]).toDouble()).toList(), labels: visible.map((row) => label(row[labelKey])).toList(), valuesText: visible.length <= 12 ? visible.map((row) => compactValue(row[valueKey])).toList() : const [], color: color))),
        Padding(padding: const EdgeInsets.only(top: 2), child: Text(axisDescription(), style: const TextStyle(fontSize: 11, color: Colors.black54))),
        Text('Máximo en el gráfico: $maximumLabel', style: const TextStyle(fontSize: 12, color: Colors.black54)),
      ],
    ])));
  }
}

class _StatisticsBarPainter extends CustomPainter {
  const _StatisticsBarPainter({required this.values, required this.labels, required this.valuesText, required this.color});
  final List<double> values;
  final List<String> labels;
  final List<String> valuesText;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    const margin = 8.0;
    const labelHeight = 34.0;
    final height = size.height - labelHeight - margin;
    final width = size.width - margin * 2;
    final maxValue = values.fold<double>(0, (max, value) => value > max ? value : max);
    if (maxValue <= 0 || values.isEmpty) return;
    final guide = Paint()..color = const Color(0xFFE6E4DF)..strokeWidth = 1;
    for (var i = 0; i <= 3; i++) {
      final y = margin + height * i / 3;
      canvas.drawLine(Offset(margin, y), Offset(margin + width, y), guide);
    }
    final slot = width / values.length;
    final barWidth = slot * (values.length > 12 ? 0.52 : 0.62);
    for (var i = 0; i < values.length; i++) {
      final barHeight = height * values[i] / maxValue;
      final x = margin + slot * i + (slot - barWidth) / 2;
      final y = margin + height - barHeight;
      canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(x, y, barWidth, barHeight), const Radius.circular(4)), Paint()..color = color.withOpacity(0.84));
      if (valuesText.length == values.length) {
        final valueText = TextPainter(text: TextSpan(text: valuesText[i], style: const TextStyle(color: Colors.black87, fontSize: 8, fontWeight: FontWeight.w600)), textDirection: TextDirection.ltr, maxLines: 1)..layout(maxWidth: slot);
        valueText.paint(canvas, Offset(margin + slot * i + (slot - valueText.width) / 2, (y - 14).clamp(0.0, size.height).toDouble()));
      }
      final text = TextPainter(text: TextSpan(text: labels[i], style: const TextStyle(color: Colors.black54, fontSize: 9)), textDirection: TextDirection.ltr, maxLines: 1)..layout(maxWidth: slot);
      text.paint(canvas, Offset(margin + slot * i + (slot - text.width) / 2, margin + height + 5));
    }
  }

  @override
  bool shouldRepaint(covariant _StatisticsBarPainter old) => old.values != values || old.labels != labels || old.valuesText != valuesText || old.color != color;
}

class StatisticsRankingCard extends StatelessWidget {
  const StatisticsRankingCard({super.key, required this.title, required this.data, required this.labelKey, required this.valueKey});
  final String title, labelKey, valueKey;
  final List<Map<String, dynamic>> data;

  @override
  Widget build(BuildContext context) {
    final maxValue = data.fold<double>(0, (max, row) { final value = _asNum(row[valueKey]).toDouble(); return value > max ? value : max; });
    return Card(child: Padding(padding: const EdgeInsets.all(14), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(title, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
      if (data.isEmpty) const Padding(padding: EdgeInsets.only(top: 8), child: Text('Sin datos para este período')),
      ...data.take(8).map((row) {
        final value = _asNum(row[valueKey]).toDouble();
        return Padding(padding: const EdgeInsets.only(top: 10), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [Expanded(child: Text(row[labelKey]?.toString() ?? 'Sin nombre')), Text('${value.toStringAsFixed(value == value.roundToDouble() ? 0 : 1)} uds.')]),
          const SizedBox(height: 4),
          LinearProgressIndicator(value: maxValue == 0 ? 0 : value / maxValue, minHeight: 5, borderRadius: BorderRadius.circular(6), color: green, backgroundColor: const Color(0xFFE8E6E1)),
        ]));
      }),
    ])));
  }
}

class StatisticsBreakdownCard extends StatelessWidget {
  const StatisticsBreakdownCard({super.key, required this.title, required this.data, required this.labelKey, required this.valueKey, this.money = false, this.labels = const {}});
  final String title, labelKey, valueKey;
  final List<Map<String, dynamic>> data;
  final bool money;
  final Map<String, String> labels;

  @override
  Widget build(BuildContext context) => Card(child: Padding(padding: const EdgeInsets.all(14), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
    Text(title, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
    if (data.isEmpty) const Padding(padding: EdgeInsets.only(top: 8), child: Text('Sin datos para este período')),
    ...data.map((row) {
      final key = row[labelKey]?.toString() ?? '';
      return ListTile(contentPadding: EdgeInsets.zero, dense: true, title: Text(labels[key] ?? key), subtitle: row['tickets'] == null ? null : Text('${row['tickets']} ventas'), trailing: Text(money ? cash(row[valueKey]) : '${row[valueKey] ?? 0}', style: const TextStyle(fontWeight: FontWeight.w700)));
    }),
  ])));
}

class DeliveredSales extends StatefulWidget {
  const DeliveredSales({super.key, required this.api, required this.database});
  final ApiClient api;
  final PosDatabase database;

  @override
  State<DeliveredSales> createState() => _DeliveredSalesState();
}

class _DeliveredSalesState extends State<DeliveredSales> {
  late Future<List<Map<String, dynamic>>> sales = salesHistoryWithOfflineCache(
    api: widget.api,
    database: widget.database,
  );

  void reload() => setState(() {
    sales = salesHistoryWithOfflineCache(
      api: widget.api,
      database: widget.database,
    );
  });

  Future<void> deleteSale(Map<String, dynamic> sale) async {
    final reference = sale['reference']?.toString() ?? '';
    if (reference.isEmpty) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Eliminar venta'),
        content: Text(
          '¿Eliminar la venta de ${sale['customer_name'] ?? 'Cliente'} por ${cash(sale['total'])}? Se excluirá de los ingresos y se devolverán al inventario los insumos descontados.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Volver'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red.shade700),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Eliminar venta'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await widget.database.deleteSale(reference);
      reload();
      final token = await widget.api.token;
      if (token != null) {
        unawaited(widget.api.sync(widget.database).catchError((_) {}));
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Venta eliminada del historial.')),
        );
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('No se pudo eliminar la venta: $error')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Historial de ventas'),
      actions: [
        IconButton(
          onPressed: reload,
          tooltip: 'Actualizar historial',
          icon: const Icon(Icons.refresh),
        ),
      ],
    ),
    body: FutureBuilder<List<Map<String, dynamic>>>(
      future: sales,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snapshot.hasError) return EmptyCard(snapshot.error.toString());
        final rows = snapshot.data ?? const <Map<String, dynamic>>[];
        if (rows.isEmpty) {
          return const EmptyCard(
            'Todavía no hay ventas confirmadas guardadas.',
          );
        }
        final offline = rows.any((row) => row['_offline'] == true);
        final pendingRows = rows.any((row) => row['_pending'] == true);
        return RefreshIndicator(
          onRefresh: () async => reload(),
          child: ListView(
            padding: const EdgeInsets.all(12),
            children: [
              if (offline)
                const Card(
                  color: Color(0xFFFFF1E8),
                  child: ListTile(
                    leading: Icon(Icons.cloud_off, color: orange),
                    title: Text('Historial guardado en este teléfono'),
                    subtitle: Text('Puede no incluir ventas recientes.'),
                  ),
                ),
              if (pendingRows)
                const Card(
                  color: Color(0xFFFFF7E8),
                  child: ListTile(
                    leading: Icon(Icons.sync, color: orange),
                    title: Text('Ventas locales incluidas'),
                    subtitle: Text('Se guardaron en el teléfono y se sincronizarán con D1 cuando haya conexión.'),
                  ),
                ),
              ...rows.map((row) => DeliveredSaleCard(
                    sale: row,
                    onDelete: row['type'] == 'VENTA' && row['order_id'] == null
                        ? () => deleteSale(row)
                        : null,
                  )),
            ],
          ),
        );
      },
    ),
  );
}

class DeliveredSaleCard extends StatelessWidget {
  const DeliveredSaleCard({super.key, required this.sale, this.onDelete});
  final Map<String, dynamic> sale;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final isQuickSale = sale['type'] == 'VENTA';
    final sourceLabel = isQuickSale ? 'Venta' : 'Pedido';
    final modality = isQuickSale
        ? sale['modality']?.toString() == 'DOMICILIO'
              ? 'Domicilio'
              : 'Sin domicilio'
        : switch (sale['modality']?.toString()) {
            'DOMICILIO' => 'Domicilio',
            'LLEVAR' => 'Para llevar',
            _ => 'Local',
          };
    final reference =
        sale['order_id']?.toString() ??
        sale['reference']?.toString().substring(0, 8) ??
        '';
    final items = sale['products'] as List<dynamic>? ?? const [];
    final address = sale['address']?.toString() ?? '';
    final phone = sale['phone']?.toString() ?? '';

    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    sale['customer_name']?.toString().isNotEmpty == true
                        ? sale['customer_name'].toString()
                        : 'Cliente',
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                if (onDelete != null)
                  IconButton(
                    onPressed: onDelete,
                    tooltip: 'Eliminar venta',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.delete_outline, color: Colors.red),
                  ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFFE6F3ED),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    sourceLabel,
                    style: const TextStyle(
                      color: green,
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 3),
            Text(
              '${reference.isEmpty ? '' : '#$reference · '}${sale['sold_at'] ?? ''}',
              style: const TextStyle(color: Colors.black54, fontSize: 12),
            ),
            if (sale['_pending'] == true)
              const Padding(
                padding: EdgeInsets.only(top: 5),
                child: Text(
                  'Guardada en este teléfono · pendiente de sincronizar',
                  style: TextStyle(color: orange, fontWeight: FontWeight.w700),
                ),
              ),
            if (phone.isNotEmpty) Text('Celular: $phone'),
            const Divider(height: 22),
            ...items.map((value) {
              if (value is! Map) return const SizedBox.shrink();
              final item = Map<String, dynamic>.from(value);
              final quantity = int.tryParse(item['quantity'].toString()) ?? 1;
              final unitPrice = item['price'] ?? 0;
              final modifiers = item['modifiers'];
              final notes = item['notes']?.toString() ?? '';
              return Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            '$quantity × ${item['name'] ?? 'Producto'}',
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                        ),
                        Text(
                          cash(
                            (num.tryParse(unitPrice.toString()) ?? 0) *
                                quantity,
                          ),
                        ),
                      ],
                    ),
                    if (modifiers is List && modifiers.isNotEmpty)
                      Text(
                        'Adiciones: ${modifiers.join(', ')}',
                        style: const TextStyle(
                          color: Colors.black54,
                          fontSize: 12,
                        ),
                      ),
                    if (notes.isNotEmpty)
                      Text(
                        'Nota: $notes',
                        style: const TextStyle(
                          color: Colors.black54,
                          fontSize: 12,
                        ),
                      ),
                  ],
                ),
              );
            }),
            const Divider(height: 18),
            _saleDetail('Pago', sale['payment_method']?.toString() ?? ''),
            _saleDetail('Efectivo', cash(sale['cash'])),
            _saleDetail('Transferencia', cash(sale['transfer'])),
            _saleDetail('Entrega', modality),
            if (address.isNotEmpty) _saleDetail('Dirección', address),
            if ((num.tryParse(sale['delivery_fee'].toString()) ?? 0) > 0)
              _saleDetail('Domicilio', cash(sale['delivery_fee'])),
            const Divider(height: 18),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text(
                  'TOTAL',
                  style: TextStyle(fontWeight: FontWeight.w800),
                ),
                Text(
                  cash(sale['total']),
                  style: const TextStyle(
                    color: green,
                    fontWeight: FontWeight.w900,
                    fontSize: 18,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _saleDetail(String title, String value) => Padding(
    padding: const EdgeInsets.only(bottom: 4),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 92,
          child: Text(title, style: const TextStyle(color: Colors.black54)),
        ),
        Expanded(child: Text(value)),
      ],
    ),
  );
}

class Audit extends StatelessWidget {
  const Audit({super.key, required this.api});
  final ApiClient api;
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Auditoría')),
    body: FutureBuilder<Map<String, dynamic>>(
      future: api.audit(),
      builder: (context, s) {
        if (s.connectionState != ConnectionState.done)
          return const Center(child: CircularProgressIndicator());
        final rows = s.data?['records'] as List<dynamic>? ?? const [];
        if (rows.isEmpty)
          return const EmptyCard('Sin acciones registradas todavía.');
        return ListView.builder(
          padding: const EdgeInsets.all(12),
          itemCount: rows.length,
          itemBuilder: (context, i) {
            final r = rows[i] as Map<String, dynamic>;
            return Card(
              child: ListTile(
                title: Text(r['accion'].toString()),
                subtitle: Text(
                  r['usuario'].toString() + ' · ' + r['motivo'].toString(),
                ),
              ),
            );
          },
        );
      },
    ),
  );
}

class ListTileCard extends StatelessWidget {
  const ListTileCard({
    super.key,
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.onTap,
  });
  final String title, subtitle;
  final IconData icon;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Card(
    child: ListTile(
      leading: Icon(icon, color: green),
      title: Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
      subtitle: Text(subtitle),
      trailing: const Icon(Icons.chevron_right),
      onTap: onTap,
    ),
  );
}

class EmptyCard extends StatelessWidget {
  const EmptyCard(this.message, {super.key});
  final String message;
  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(28),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.inbox_outlined, size: 40, color: orange),
          const SizedBox(height: 8),
          Text(
            message,
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.black54),
          ),
        ],
      ),
    ),
  );
}

String cash(Object? value) {
  final number = value is num
      ? value.round()
      : int.tryParse(value?.toString() ?? '') ?? 0;
  final raw = number.abs().toString();
  final out = StringBuffer();
  for (var i = 0; i < raw.length; i++) {
    out.write(raw[i]);
    final left = raw.length - i - 1;
    if (left > 0 && left % 3 == 0) out.write('.');
  }
  return '\$' + (number < 0 ? '-' : '') + out.toString();
}
