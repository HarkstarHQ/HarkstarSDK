/** Receives a tapped notification's deeplink. */
export type DeeplinkHandler = (url: string) => void;

/**
 * The app's deeplink handlers, and the links waiting for one.
 *
 * Native code holds every link until JavaScript asks for it (`takeDeeplinks`), the tap that launched
 * the app included, since that tap comes before any JavaScript runs. Here, a link that arrives while
 * no handler is set waits for the next one — a router that mounts late still gets the link that
 * brought the person in.
 */
export class Deeplinks {
  private handlers: DeeplinkHandler[] = [];
  private waiting: string[] = [];

  /** Adds a handler, hands it every waiting link, and returns a function that removes it. */
  add(handler: DeeplinkHandler): () => void {
    this.handlers.push(handler);
    const waiting = this.waiting;
    this.waiting = [];
    for (const url of waiting) this.call(handler, url);
    return () => {
      this.handlers = this.handlers.filter((h) => h !== handler);
    };
  }

  /** A link from a tap: to every handler, or kept for the first one added. */
  deliver(url: string): void {
    if (this.handlers.length === 0) {
      this.waiting.push(url);
      return;
    }
    for (const handler of [...this.handlers]) this.call(handler, url);
  }

  /** Links waiting for a handler, for tests and diagnostics. */
  get pending(): readonly string[] {
    return this.waiting;
  }

  // A handler that throws must not stop the others, nor the library.
  private call(handler: DeeplinkHandler, url: string): void {
    try {
      handler(url);
    } catch (error) {
      console.warn(`[Harkstar] an onDeeplink handler threw: ${String(error)}`);
    }
  }
}
