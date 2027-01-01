// The Safari extension's connection to the Mac app (ADR 0077), in place of the Chromium extension's background.js: Safari gives
// an extension no lasting native connection, so one request at a time names every tab's issue and what is known about it, and
// the app's extension answers it once something changed or after a while. Only questions: nothing here can change anything.
// Messages: PercolatorClient's SafariIssueLink.swift.
const FIRST_RETRY = 1000;
const LAST_RETRY = 60000;

const client = crypto.randomUUID();
const tabs = new Map(); // id -> { port, url, state, link }
let nextID = 1;
let round = 0; // the request that counts; an older one's answer is dropped
let retry = FIRST_RETRY;
let retrying = null;

const ask = async () => {
  clearTimeout(retrying);
  retrying = null;
  round += 1;
  const mine = round;
  while (mine === round) {
    const asks = [...tabs].filter(([, tab]) => tab.url).map(([id, { url, state, link }]) => ({ id, url, state, link }));
    if (!asks.length) return;
    let answer = null;
    try {
      // Safari passes it to the app's own extension, whatever the name.
      answer = await chrome.runtime.sendNativeMessage('percolator', { client, version: chrome.runtime.getManifest().version, asks });
    } catch {
      // Ended, or replaced by an update.
    }
    if (mine !== round) return;
    if (!answer || answer.refused || !Array.isArray(answer.answers)) {
      for (const tab of tabs.values()) tell(tab, null, null);
      retrying = setTimeout(ask, retry);
      retry = Math.min(retry * 2, LAST_RETRY);
      return;
    }
    retry = FIRST_RETRY;
    for (const { id, state, link } of answer.answers) {
      const tab = tabs.get(id);
      if (tab && tab.url) tell(tab, state || null, link || null);
    }
  }
};

const tell = (tab, state, link) => {
  tab.state = state;
  tab.link = link;
  tab.port.postMessage({ state, link });
};

chrome.runtime.onConnect.addListener((port) => {
  const id = nextID;
  nextID += 1;
  const tab = { port, url: null, state: null, link: null };
  tabs.set(id, tab);
  port.onMessage.addListener((message) => {
    tab.url = typeof message.url === 'string' ? message.url : null;
    tab.state = null;
    tab.link = null;
    ask();
  });
  port.onDisconnect.addListener(() => {
    tabs.delete(id);
    ask();
  });
});
