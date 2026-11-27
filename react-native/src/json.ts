/** Event properties and traits: what JSON can say. */
export type Properties = Record<string, unknown>;

/**
 * Properties as JSON text for the native side. Text cut in the middle of an emoji leaves half of it —
 * a lone surrogate — which JSON.stringify writes as an escape that iOS's parser refuses, losing every
 * property of the event: such a half is replaced by U+FFFD, as a well-formed string would have it.
 * What JSON cannot say at all (a BigInt, a cycle) leaves the properties out, with a warning.
 */
export function propertiesJson(values: Properties | undefined): string {
  try {
    return JSON.stringify(values ?? {}, (_key, value) => (typeof value === 'string' ? wellFormed(value) : value)) ?? '{}';
  } catch (error) {
    console.warn(`[Harkstar] properties that are not JSON were left out: ${String(error)}`);
    return '{}';
  }
}

function wellFormed(text: string): string {
  let result = '';
  for (let i = 0; i < text.length; i++) {
    const unit = text.charCodeAt(i);
    if (unit >= 0xd800 && unit <= 0xdbff) {
      const next = text.charCodeAt(i + 1);
      if (next >= 0xdc00 && next <= 0xdfff) {
        result += text[i] + text[i + 1];
        i++;
      } else {
        result += '�';
      }
    } else if (unit >= 0xdc00 && unit <= 0xdfff) {
      result += '�';
    } else {
      result += text[i];
    }
  }
  return result;
}
