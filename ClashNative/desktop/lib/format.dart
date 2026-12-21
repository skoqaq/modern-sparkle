String traffic(num n) {
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var i = 0;
  double v = n.toDouble();
  while (v >= 1024 && i < units.length - 1) {
    v /= 1024;
    i++;
  }
  return '${i == 0 ? v.toInt() : v.toStringAsFixed(1)} ${units[i]}';
}

String stamp(num seconds) {
  final t = DateTime.fromMillisecondsSinceEpoch(seconds.toInt() * 1000);
  String p(int n) => n.toString().padLeft(2, '0');
  return '${t.year}-${p(t.month)}-${p(t.day)} ${p(t.hour)}:${p(t.minute)}:${p(t.second)}';
}
