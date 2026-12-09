import 'package:aves/sync/gi_style.dart';
import 'package:material_ui/material_ui.dart';

/// Ícono de cada sección de Ajustes, con el mismo estilo de la pantalla principal.
class const SettingsTileLeading({
  super.key,
  required final IconData icon,
  required final Color color,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => GiIconBadge(icon: icon, color: color, size: 40);
}
