// Percolator's section on GitHub in this browser (ADR 0073, 0076): helpers/issue-section draws it, unchanged, with this
// extension as the connection. A click opens a link to the app, which starts nothing by itself.
(() => {
  const LINK = /^percolator(-dev)?:\/\/(session|issue)\?/;
  const FIRST_RETRY = 1000;
  const LAST_RETRY = 60000;
  let section = null;
  let port = null;
  let issue = null; // the one the address names, as WorkItem.key
  let answer = null; // the last one about `issue`
  let retry = FIRST_RETRY;
  let retrying = null;

  const address = (key) => {
    const [, repository, number] = /^(.+)#(\d+)$/.exec(key);
    return `https://github.com/${repository}/issues/${number}`;
  };

  const leave = () => {
    clearTimeout(retrying);
    retrying = null;
    if (port) port.disconnect();
    port = null;
  };

  const connect = () => {
    retrying = null;
    let connection;
    try {
      connection = chrome.runtime.connect();
    } catch {
      // This extension was reloaded or removed: the page keeps the old script, which can reach nothing any more.
      if (section) section.stop();
      return;
    }
    port = connection;
    connection.onMessage.addListener((message) => {
      if (port !== connection || (message.state && message.state.issue !== issue)) return;
      retry = FIRST_RETRY;
      answer = message;
      section.update(message.state);
    });
    // The browser stops an extension's worker when it likes.
    connection.onDisconnect.addListener(() => {
      if (port !== connection) return;
      port = null;
      if (!issue) return;
      retrying = setTimeout(connect, retry);
      retry = Math.min(retry * 2, LAST_RETRY);
    });
    connection.postMessage({ url: address(issue) });
  };

  section = globalThis.percolatorSection(globalThis.percolatorSites.github, {
    ask(key) {
      issue = key;
      answer = null;
      if (!issue) leave();
      else if (port) port.postMessage({ url: address(issue) });
      else if (!retrying) connect();
    },
    act(click) {
      const link = answer && answer.state && answer.state.issue === click.issue && answer.link;
      if (link && LINK.test(link)) location.assign(link);
    },
  });

  // A page kept for Back and Forward loses its connection.
  addEventListener('pageshow', (event) => {
    if (event.persisted && issue && !port && !retrying) connect();
  });
})();
