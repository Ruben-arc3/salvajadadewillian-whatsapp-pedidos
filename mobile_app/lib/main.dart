import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';
import 'data/api_client.dart';
import 'data/pos_database.dart';

const green = Color(0xFF155F4B);
const orange = Color(0xFFE78A24);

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
  @override
  void initState() {
    super.initState();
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
            onLogout: () => setState(() => signedIn = false),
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
      final user = await widget.api.login(name.text, pin.text);
      await widget.database
          .into(widget.database.localSettings)
          .insertOnConflictUpdate(
            LocalSettingsCompanion.insert(
              key: 'user_id',
              value: user['user_id'].toString(),
            ),
          );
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
                      'Las operaciones quedan guardadas en el teléfono cuando no hay internet.',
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
  int index = 0;
  String role = 'CAJERO';
  bool online = false;
  String? refreshError;
  @override
  void initState() {
    super.initState();
    widget.api.role.then((v) {
      if (mounted) setState(() => role = v ?? 'CAJERO');
    });
    refresh();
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
      }
      return;
    }

    var section = 'sincronización de operaciones';
    try {
      await sync.syncNow();
      section = 'caja compartida';
      final dashboard = await widget.api.dashboard();
      await widget.database.cacheSharedShift(
        dashboard['open_shift'] as Map<String, dynamic>?,
      );
      section = 'catálogo';
      await widget.database.cacheCatalog(await widget.api.catalog());
      section = 'inventario';
      await widget.database.cacheIngredients(await widget.api.inventory());
      if (mounted) setState(() => refreshError = null);
    } catch (error) {
      if (mounted) {
        setState(() {
          online = true;
          refreshError =
              'Worker conectado; no se pudo actualizar $section: $error';
        });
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
        onDestinationSelected: (i) => setState(() => index = i),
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
  });
  final PosDatabase database;
  final ApiClient api;
  final SyncCoordinator sync;
  final String role;
  final bool online;
  final String? refreshError;
  final Future<void> Function() onRefresh;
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
            role == 'ADMIN' ? 'Resumen de hoy' : 'Resumen de tu turno',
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
          FutureBuilder<Map<String, dynamic>>(
            future: api.dashboard(),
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
              final salesByOrigin =
                  s.data?['sales_by_origin'] as List<dynamic>? ?? const [];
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
                  if (isAdmin && salesByOrigin.isNotEmpty)
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 10,
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'Ventas de hoy por origen',
                              style: TextStyle(fontWeight: FontWeight.w700),
                            ),
                            const SizedBox(height: 5),
                            ...salesByOrigin.map((value) {
                              final row = value as Map<String, dynamic>;
                              final source = row['source']?.toString();
                              return Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 3,
                                ),
                                child: Row(
                                  mainAxisAlignment:
                                      MainAxisAlignment.spaceBetween,
                                  children: [
                                    Text(
                                      source == 'WHATSAPP'
                                          ? 'WhatsApp'
                                          : 'Local',
                                    ),
                                    Text(
                                      '${row['tickets'] ?? 0} ventas · ${cash(row['total'])}',
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ],
                                ),
                              );
                            }),
                          ],
                        ),
                      ),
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
          StreamBuilder<int>(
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
          StreamBuilder<List<SyncOutboxData>>(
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
                subtitle: Text(
                  s.data == null
                      ? 'Abre caja en la pestaña Caja.'
                      : 'Base: ' + cash(s.data!.openingCash),
                ),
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
    if (order.source == 'LOCAL') {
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
      return;
    }
    final eventId = await database.recordWhatsappDelivery(
      orderId: order.orderId,
      shiftId: shift.shiftId,
    );
    await sync.syncNow();
    final syncEvent = await database.syncEvent(eventId);
    Map<String, dynamic> syncResult = const {};
    try {
      if (syncEvent?.serverResultJson != null) {
        syncResult =
            jsonDecode(syncEvent!.serverResultJson!) as Map<String, dynamic>;
      }
    } catch (_) {}
    await onRefresh();
    final messageError =
        syncResult['message_error']?.toString() ??
        'revisa el token o la ventana de 24 horas.';
    if (context.mounted) {
      final sent =
          syncEvent?.syncedAt != null && syncResult['message_sent'] == true;
      showActionMessage(
        context,
        sent
            ? 'Pedido entregado y mensaje enviado por WhatsApp.'
            : syncEvent?.syncedAt != null
            ? 'Pedido entregado, pero WhatsApp no pudo enviar el mensaje: $messageError'
            : syncEvent?.lastError != null
            ? 'Entrega guardada; falta sincronizar: ${syncEvent!.lastError}'
            : 'Entrega guardada. El mensaje se enviará al sincronizar con internet.',
        error: syncEvent?.syncedAt != null && !sent,
      );
    }
  }

  @override
  Widget build(BuildContext context) => DefaultTabController(
    length: 2,
    child: Scaffold(
      appBar: AppBar(
        title: const Text('Pedidos'),
        bottom: const TabBar(
          tabs: [
            Tab(text: 'WhatsApp', icon: Icon(Icons.chat_bubble_outline)),
            Tab(text: 'Local', icon: Icon(Icons.storefront_outlined)),
          ],
        ),
        actions: [
          IconButton(onPressed: onRefresh, icon: const Icon(Icons.refresh)),
        ],
      ),
      body: StreamBuilder<List<CachedOrder>>(
        stream: database.watchOrders(),
        builder: (context, snapshot) {
          final rows = snapshot.data ?? const <CachedOrder>[];
          return TabBarView(
            children: [
              _orderList(
                context,
                rows
                    .where(
                      (row) =>
                          row.source == 'WHATSAPP' && row.status != 'ENTREGADO',
                    )
                    .toList(),
              ),
              _orderList(
                context,
                rows
                    .where(
                      (row) =>
                          row.source == 'LOCAL' && row.status != 'ENTREGADO',
                    )
                    .toList(),
              ),
            ],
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
                  '${order.source == 'LOCAL' ? 'LOCAL' : 'WHATSAPP'} · ${order.status}',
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
  String? selectedCategory;
  String? localOrderRequestId;
  String? message;
  bool busy = false;
  int unitPrice(CachedProduct product) {
    final additions = selectedAdditions[product.productId] ?? const [];
    if (additions.isEmpty) return product.price;
    return (additions.last['final_price'] as num?)?.round() ?? product.price;
  }

  Future<void> addInventoryAddition(CachedProduct product) async {
    final inventory = await widget.database.allCachedIngredients();
    if (!mounted) return;
    final available = inventory.where((item) => item.quantity > 0).toList();
    if (available.isEmpty) {
      showActionMessage(
        context,
        'No hay insumos con existencia para agregar.',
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
        productQuantity: cart[product.productId] ?? 1,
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
    final options = await showDialog<Map<String, Object?>>(
      context: context,
      builder: (context) => const SaleOptionsDialog(),
    );
    if (!mounted || options == null) return;
    final total = subtotal + (options['delivery_fee'] as int? ?? 0);
    final payment = await showDialog<Map<String, int>>(
      context: context,
      builder: (context) => PaymentDialog(total: total),
    );
    if (!mounted || payment == null) return;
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
      await widget.sync.syncNow();
      final syncEvent = await widget.database.syncEvent(saleId);
      await widget.onSaleSaved?.call();
      setState(
        () => message = syncEvent?.syncedAt != null
            ? 'Venta guardada y sincronizada con D1.'
            : syncEvent?.lastError != null
            ? 'Venta guardada en el teléfono; D1 respondió: ${syncEvent!.lastError}'
            : 'Venta guardada en el teléfono y pendiente de sincronizar.',
      );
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
        final visibleProducts = selectedCategory == null
            ? saleProducts
            : saleProducts
                  .where((p) => p.category == selectedCategory)
                  .toList();
        if (selectedCategory != null &&
            !categories.contains(selectedCategory)) {
          selectedCategory = null;
        }
        final total = saleProducts
            .where((p) => cart.containsKey(p.productId))
            .fold<int>(0, (n, p) => n + unitPrice(p) * cart[p.productId]!);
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
    required this.productQuantity,
  });

  final String productName;
  final List<CachedIngredient> ingredients;
  final int initialFinalPrice;
  final int productQuantity;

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
        amount * widget.productQuantity > selected.first.quantity ||
        (selected.first.unit == 'UNIDAD' && amount % 1 != 0) ||
        finalPrice == null ||
        finalPrice < 0) {
      setState(
        () => error = 'Revisa la cantidad disponible y el precio final.',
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
              quantity.text = item.quantity < 1
                  ? item.quantity.toString()
                  : '1';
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

class SaleOptionsDialog extends StatefulWidget {
  const SaleOptionsDialog({super.key});
  @override
  State<SaleOptionsDialog> createState() => _SaleOptionsDialogState();
}

class _SaleOptionsDialogState extends State<SaleOptionsDialog> {
  String source = 'LOCAL';
  String modality = 'LOCAL';
  final customer = TextEditingController(),
      address = TextEditingController(),
      fee = TextEditingController(text: '0');
  @override
  void dispose() {
    customer.dispose();
    address.dispose();
    fee.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Entrega del pedido'),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          DropdownButtonFormField<String>(
            value: source,
            decoration: const InputDecoration(labelText: 'Origen de la venta'),
            items: const [
              DropdownMenuItem(
                value: 'LOCAL',
                child: Text('Pedido en el local'),
              ),
              DropdownMenuItem(
                value: 'WHATSAPP',
                child: Text('Pedido por WhatsApp'),
              ),
            ],
            onChanged: (v) => setState(() => source = v ?? 'LOCAL'),
          ),
          DropdownButtonFormField<String>(
            value: modality,
            decoration: const InputDecoration(labelText: 'Modalidad'),
            items: const [
              DropdownMenuItem(value: 'LOCAL', child: Text('Consumo en local')),
              DropdownMenuItem(value: 'LLEVAR', child: Text('Para llevar')),
              DropdownMenuItem(value: 'DOMICILIO', child: Text('Domicilio')),
            ],
            onChanged: (v) => setState(() => modality = v ?? 'LOCAL'),
          ),
          TextField(
            controller: customer,
            decoration: const InputDecoration(labelText: 'Nombre (opcional)'),
          ),
          if (modality == 'DOMICILIO') ...[
            TextField(
              controller: address,
              decoration: const InputDecoration(labelText: 'Dirección'),
            ),
            TextField(
              controller: fee,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: 'Tarifa de domicilio',
              ),
            ),
          ],
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Volver'),
      ),
      FilledButton(
        onPressed: () {
          final amount = int.tryParse(fee.text) ?? 0;
          if (modality == 'DOMICILIO' && address.text.trim().isEmpty) return;
          Navigator.pop(context, <String, Object?>{
            'source': source,
            'modality': modality,
            'customer': customer.text.trim(),
            'address': address.text.trim(),
            'delivery_fee': modality == 'DOMICILIO' ? amount : 0,
          });
        },
        child: const Text('Continuar'),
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
    dashboardFuture = widget.api.dashboard();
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
    final data = await widget.api.dashboard();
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
        setState(() => dashboardFuture = loadSharedDashboard());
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
          onPressed: () => setState(() => dashboardFuture = loadSharedDashboard()),
          icon: const Icon(Icons.refresh),
        ),
      ],
    ),
    body: FutureBuilder<LocalShift?>(
      future: widget.database.getOpenShift(),
      builder: (context, s) {
        final shift = s.data;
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
    if (quantity == null ||
        quantity == 0 ||
        note.isEmpty ||
        (type == 'inventory_purchase' &&
            (totalCost <= 0 || totalCost % 1 != 0))) {
      showActionMessage(
        context,
        'Revisa cantidad, costo y motivo.',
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
                trailing: widget.role == 'ADMIN'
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
          subtitle: 'Nombre, categoría y precio',
          icon: Icons.add_box,
          onTap: () => productDialog(context, api, onRefresh),
        ),
        ListTileCard(
          title: 'Editar o activar productos',
          subtitle: 'Cambiar precio y disponibilidad',
          icon: Icons.edit_note,
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => ProductManagement(api: api, onRefresh: onRefresh),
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
          title: 'Configurar adiciones desde insumos',
          subtitle: 'Elige el insumo, el precio extra y los productos',
          icon: Icons.add_circle_outline,
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => ModifierPage(database: database, api: api),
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

class ProductEditDialog extends StatefulWidget {
  const ProductEditDialog({super.key, required this.product});

  final Map<String, dynamic> product;

  @override
  State<ProductEditDialog> createState() => _ProductEditDialogState();
}

class _ProductEditDialogState extends State<ProductEditDialog> {
  late final name = TextEditingController(
    text: widget.product['name'].toString(),
  );
  late final category = TextEditingController(
    text: widget.product['category'].toString(),
  );
  late final description = TextEditingController(
    text: widget.product['description'].toString(),
  );
  late final price = TextEditingController(
    text: widget.product['price'].toString(),
  );
  final reason = TextEditingController();

  @override
  void dispose() {
    name.dispose();
    category.dispose();
    description.dispose();
    price.dispose();
    reason.dispose();
    super.dispose();
  }

  void save() {
    final parsedPrice = int.tryParse(price.text.trim());
    if (name.text.trim().isEmpty ||
        category.text.trim().isEmpty ||
        parsedPrice == null ||
        reason.text.trim().isEmpty) {
      showActionMessage(
        context,
        'Completa los datos y el motivo.',
        error: true,
      );
      return;
    }
    Navigator.pop(context, <String, Object?>{
      'id': widget.product['id'],
      'name': name.text.trim(),
      'category': category.text.trim(),
      'description': description.text.trim(),
      'price': parsedPrice,
      'active':
          widget.product['active'] == true || widget.product['active'] == 1,
      'reason': reason.text.trim(),
    });
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Editar producto'),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: name,
            decoration: const InputDecoration(labelText: 'Nombre'),
          ),
          TextField(
            controller: category,
            decoration: const InputDecoration(labelText: 'Categoría'),
          ),
          TextField(
            controller: description,
            decoration: const InputDecoration(labelText: 'Descripción'),
          ),
          TextField(
            controller: price,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: 'Precio'),
          ),
          TextField(
            controller: reason,
            decoration: const InputDecoration(labelText: 'Motivo del cambio'),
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
    required this.onRefresh,
  });
  final ApiClient api;
  final Future<void> Function() onRefresh;
  @override
  State<ProductManagement> createState() => _ProductManagementState();
}

class _ProductManagementState extends State<ProductManagement> {
  late Future<List<Map<String, dynamic>>> products = widget.api.adminProducts();
  void reload() => setState(() => products = widget.api.adminProducts());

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
    final values = await showDialog<Map<String, Object?>>(
      context: context,
      builder: (_) => ProductEditDialog(product: product),
    );
    if (values == null || !mounted) return;
    try {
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

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Productos')),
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
                  '${product['category']} · ${cash(product['price'])} · ${active ? 'Activo' : 'Inactivo'}',
                ),
                trailing: PopupMenuButton<String>(
                  onSelected: (value) =>
                      value == 'edit' ? edit(product) : pause(product),
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: 'edit', child: Text('Editar')),
                    PopupMenuItem(
                      value: 'pause',
                      child: Text('Activar / desactivar'),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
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
    if (mounted) setState(() => recipes = widget.database.recipeOverview());
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Recetas existentes'),
      actions: [
        IconButton(
          tooltip: 'Actualizar',
          onPressed: () =>
              setState(() => recipes = widget.database.recipeOverview()),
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
                if (mounted)
                  setState(() => recipes = widget.database.recipeOverview());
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
  final values = await showDialog<Map<String, Object?>>(
    context: context,
    builder: (_) => const EntryDialog(
      title: 'Nuevo producto',
      actionLabel: 'Guardar',
      fields: [
        EntryField('name', 'Nombre'),
        EntryField('category', 'Categoría'),
        EntryField('price', 'Precio', keyboardType: TextInputType.number),
      ],
    ),
  );
  if (values == null || !context.mounted) return;
  final product = <String, Object?>{
    ...values,
    'price': int.tryParse(values['price']?.toString() ?? ''),
    'reason': 'Alta de producto',
  };
  try {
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
  String source = 'LOCAL';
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
        source: source,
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
        DropdownButtonFormField<String>(
          value: source,
          decoration: const InputDecoration(
            labelText: 'Origen de la venta',
            border: OutlineInputBorder(),
          ),
          items: const [
            DropdownMenuItem(value: 'LOCAL', child: Text('Pedido en el local')),
            DropdownMenuItem(
              value: 'WHATSAPP',
              child: Text('Pedido por WhatsApp'),
            ),
          ],
          onChanged: busy
              ? null
              : (value) => setState(() => source = value ?? 'LOCAL'),
        ),
        const SizedBox(height: 8),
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
    future: widget.api.dashboard(),
    builder: (context, s) {
      if (s.connectionState != ConnectionState.done) {
        return const Center(child: CircularProgressIndicator());
      }
      if (s.hasError) return EmptyCard(s.error.toString());
      final data = s.data ?? const <String, dynamic>{};
      final summary = data['cash_summary'] as Map<String, dynamic>?;
      if (summary == null) {
        return const EmptyCard('No hay un turno abierto. Abre caja para consultar las ventas de tu turno.');
      }
      final cashSales = num.tryParse('${summary['ventas_efectivo'] ?? 0}') ?? 0;
      final transferSales = num.tryParse('${summary['ventas_transferencia'] ?? 0}') ?? 0;
      return ListView(
        padding: const EdgeInsets.all(14),
        children: [
          Text('Resumen de tu turno', style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
          const SizedBox(height: 12),
          GridView.count(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            crossAxisCount: 2,
            childAspectRatio: 1.45,
            crossAxisSpacing: 9,
            mainAxisSpacing: 9,
            children: [
              Metric(title: 'Ventas del turno', value: cash(cashSales + transferSales), icon: Icons.payments, color: green),
              Metric(title: 'Efectivo', value: cash(cashSales), icon: Icons.payments_outlined, color: green),
              Metric(title: 'Transferencias', value: cash(transferSales), icon: Icons.account_balance, color: Colors.blue),
              Metric(title: 'Efectivo esperado', value: cash(summary['efectivo_esperado']), icon: Icons.point_of_sale, color: green),
            ],
          ),
          Card(child: ListTile(title: const Text('Gastos en efectivo'), trailing: Text(cash(summary['gastos_efectivo'])))),
          Card(child: ListTile(title: const Text('Gastos por transferencia'), trailing: Text(cash(summary['gastos_transferencia'])))),
          Card(child: ListTile(title: const Text('Saldo neto por transferencia'), trailing: Text(cash(summary['transferencia_neta'])))),
          const Card(child: Padding(padding: EdgeInsets.all(12), child: Text('Este resumen corresponde únicamente a tu turno abierto. Los reportes del negocio están disponibles para ADMIN.'))),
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
      future: widget.api.reports(start: day(start), end: day(end)),
      builder: (context, s) {
        if (s.connectionState != ConnectionState.done)
          return const Center(child: CircularProgressIndicator());
        if (s.hasError) return EmptyCard(s.error.toString());
        final data = s.data ?? const {};
        final summary = data['summary'] as Map<String, dynamic>? ?? const {};
        final products = data['products'] as List<dynamic>? ?? const [];
        final hours = data['peak_hours'] as List<dynamic>? ?? const [];
        final salesByOrigin =
            data['sales_by_origin'] as List<dynamic>? ?? const [];
        final closures = data['closures'] as Map<String, dynamic>? ?? const {};
        return ListView(
          padding: const EdgeInsets.all(14),
          children: [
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
                subtitle: const Text('Ventas confirmadas · WhatsApp y local'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.push<void>(
                  context,
                  MaterialPageRoute(
                    builder: (_) => DeliveredSales(api: widget.api),
                  ),
                ),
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
            const Card(
              child: Padding(
                padding: EdgeInsets.all(12),
                child: Text(
                  'Las ventas manuales registran monto, origen, pago y domicilio; no incluyen productos ni costo de recetas.',
                ),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Ventas por origen',
              style: Theme.of(
                context,
              ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800),
            ),
            if (salesByOrigin.isEmpty)
              const EmptyCard('No hay ventas registradas en este período.')
            else
              ...salesByOrigin.map((value) {
                final row = value as Map<String, dynamic>;
                final source = row['source']?.toString() ?? 'LOCAL';
                return Card(
                  child: ListTile(
                    title: Text(source == 'WHATSAPP' ? 'WhatsApp' : 'Local'),
                    subtitle: Text('${row['tickets'] ?? 0} ventas'),
                    trailing: Text(cash(row['total'])),
                  ),
                );
              }),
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

class DeliveredSales extends StatefulWidget {
  const DeliveredSales({super.key, required this.api});
  final ApiClient api;

  @override
  State<DeliveredSales> createState() => _DeliveredSalesState();
}

class _DeliveredSalesState extends State<DeliveredSales> {
  late Future<List<Map<String, dynamic>>> sales = widget.api.salesHistory();

  void reload() => setState(() => sales = widget.api.salesHistory());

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
        return RefreshIndicator(
          onRefresh: () async => reload(),
          child: ListView.builder(
            padding: const EdgeInsets.all(12),
            itemCount: rows.length,
            itemBuilder: (context, index) =>
                DeliveredSaleCard(sale: rows[index]),
          ),
        );
      },
    ),
  );
}

class DeliveredSaleCard extends StatelessWidget {
  const DeliveredSaleCard({super.key, required this.sale});
  final Map<String, dynamic> sale;

  @override
  Widget build(BuildContext context) {
    final isQuickSale = sale['type'] == 'VENTA';
    final isWhatsApp = sale['source'] == 'WHATSAPP';
    final sourceLabel = isQuickSale
        ? isWhatsApp
              ? 'WhatsApp'
              : 'Venta local'
        : isWhatsApp
        ? 'WhatsApp'
        : 'Pedido local';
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
                        : isWhatsApp
                        ? 'Cliente WhatsApp'
                        : 'Cliente local',
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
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
