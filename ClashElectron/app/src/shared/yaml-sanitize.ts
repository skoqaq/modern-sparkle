/**
 * Sanitize user-supplied YAML bytes before strict parsing.
 * Mirrors Go `sanitizeYAMLBytes` and Rust `sanitize_yaml_bytes`:
 * strips UTF-8 BOM and removes C0/C1 control characters except tab, LF, CR.
 */
export function sanitizeYamlText(input: Buffer | Uint8Array | string): string {
  let text =
    typeof input === 'string'
      ? input
      : Buffer.from(input).toString('utf8');
  if (text.charCodeAt(0) === 0xfeff) {
    text = text.slice(1);
  }
  return text.replace(/[\x00-\x08\x0b\x0c\x0e-\x1f\x7f-\x9f]/g, '');
}
