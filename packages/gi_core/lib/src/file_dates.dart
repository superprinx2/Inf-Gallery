/// Obtiene la fecha desde el nombre del archivo, p. ej.
/// `IMG_20240315_142233.jpg`, `PXL_20231201_101010123.mp4`, `Screenshot_2022-07-04-10-11-12.png`,
/// `VID-20200101-WA0001.mp4`. Devuelve null si no hay una fecha válida.
DateTime? dateFromFileName(String name) {
  final re = RegExp(r'(?<!\d)((?:19|20)\d{2})[-_.]?(\d{2})[-_.]?(\d{2})(?:[-_. T]?(\d{2})[-_.:]?(\d{2})[-_.:]?(\d{2})\d{0,3})?(?!\d)');
  for (final m in re.allMatches(name)) {
    final y = int.parse(m.group(1)!);
    final mo = int.parse(m.group(2)!);
    final d = int.parse(m.group(3)!);
    if (mo < 1 || mo > 12 || d < 1 || d > 31) continue;
    final h = int.tryParse(m.group(4) ?? '') ?? 0;
    final mi = int.tryParse(m.group(5) ?? '') ?? 0;
    final s = int.tryParse(m.group(6) ?? '') ?? 0;
    if (h > 23 || mi > 59 || s > 59) continue;
    final dt = DateTime(y, mo, d, h, mi, s);
    if (dt.month != mo || dt.day != d) continue; // 31 de febrero, etc.
    if (dt.isAfter(DateTime.now().add(const Duration(days: 2)))) continue;
    return dt;
  }
  return null;
}
