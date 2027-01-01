// The extension's one connection to the Mac app, through its helper (ADR 0076): every tab's question goes over it, and the
// answers go back to the tab that asked. Only questions: nothing here can change anything in Percolator.
// Messages: PercolatorClient's IssueLinkMessages.swift.
const HOSTS = {
  obiokhikcladeplannobfjopkdhmnacn: 'com.butitworks.percolator.issues',
  fombbmnpkmemjccpbaljcfcndbdkihld: 'com.butitworks.percolator.debug.issues',
};
const FIRST_RETRY = 1000;
const LAST_RETRY = 60000;
const HELLO = 3000; // how long a connection without a tab lasts: long enough for the app to see the extension

const tabs = new Map(); // id -> { port, url }
let nextID = 1;
let helper = null;
let retry = FIRST_RETRY;
let retrying = null;

const ask = (id, url) => helper.postMessage(url ? { id, url } : { id });

const connect = () => {
  clearTimeout(retrying);
  retrying = null;
  const connection = chrome.runtime.connectNative(HOSTS[chrome.runtime.id]);
  helper = connection;
  connection.onMessage.addListener((answer) => {
    retry = FIRST_RETRY;
    const tab = tabs.get(answer.id);
    if (tab && tab.url) tab.port.postMessage({ state: answer.state || null, link: answer.link || null });
  });
  // The helper isn't registered, was replaced by an update, or ended: nothing is drawn until it answers again.
  connection.onDisconnect.addListener(() => {
    void chrome.runtime.lastError; // read, or the browser logs it as unhandled
    if (helper !== connection) return;
    helper = null;
    for (const { port } of tabs.values()) port.postMessage({ state: null, link: null });
    if (!tabs.size) return;
    retrying = setTimeout(connect, retry);
    retry = Math.min(retry * 2, LAST_RETRY);
  });
  connection.postMessage({ hello: chrome.runtime.getManifest().version_name });
  for (const [id, { url }] of tabs) if (url) ask(id, url);
};

const leaveWhenUnused = () => {
  if (tabs.size) return;
  clearTimeout(retrying);
  retrying = null;
  if (helper) helper.disconnect();
  helper = null;
};

chrome.runtime.onConnect.addListener((port) => {
  const id = nextID;
  nextID += 1;
  const tab = { port, url: null };
  tabs.set(id, tab);
  port.onMessage.addListener((message) => {
    tab.url = typeof message.url === 'string' ? message.url : null;
    if (helper) ask(id, tab.url);
    else if (!retrying) connect();
  });
  port.onDisconnect.addListener(() => {
    tabs.delete(id);
    if (helper) ask(id, null);
    leaveWhenUnused();
  });
});

// Says hello once, so Percolator's settings show the extension before an issue is open.
const hello = () => {
  if (!helper && !retrying) connect();
  setTimeout(leaveWhenUnused, HELLO);
};
chrome.runtime.onInstalled.addListener(hello);
chrome.runtime.onStartup.addListener(hello);
