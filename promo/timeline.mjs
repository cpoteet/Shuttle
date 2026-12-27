// Every time in the film, in beats. The picture and the music both read this file.
export const BPM = 112;
export const BEAT = 60 / BPM;
export const END = 88;

export const threads = ["red", "orange", "gold", "teal", "navy"];

export const stops = [
  { thread: 2, at: 8, asks: "Can I force push?", later: "Can I push now?" },
  { thread: 3, at: 11, asks: "Can I run the tests?", later: null },
  { thread: 0, at: 14, asks: "Can I edit this file?", later: "Hello?" },
  { thread: 1, at: 17, asks: "IP address or API key?", later: "I can wait." },
];

export const quiet = { from: 20, later: [21.5, 23.5, 25] };
export const rise = 28;
export const peeks = [30, 30.5, 31, 31.5];

export const denial = { text: "It’s Friday.", step: 0.25 };
export const answers = [
  { thread: 0, session: "storefront", from: 32, click: 34, closeUntil: 37.8, press: 40, key: "1" },
  { thread: 1, session: "api", from: 43.5, click: 45, press: 48, key: "2" },
  { thread: 2, session: "web-app", from: 50, click: 51.5, tab: 54, types: 54.75, closeUntil: 58.2, press: 60, key: "return" },
  { thread: 3, session: "ingest", from: 62, click: 63.25, press: 66, key: "1" },
];
export const says = [
  { text: "Now|you know.", from: 28.9, until: 31.7 },
  { text: "Click|a thread.", from: 32.2, until: 34.7 },
  { text: "Read it.", from: 35, until: 37.8 },
  { text: "Allow it.", from: 38, until: 41 },
  { text: "Back|to work.", from: 41.2, until: 45.1 },
  { text: "Pick|one.", from: 45.4, until: 51.5 },
  { text: "Or say|no.", from: 51.8, until: 54.3 },
  { text: "And|why.", from: 54.6, until: 61.6 },
  { text: "Last|one.", from: 63.3, until: 66.7 },
  { text: "Nobody’s|waiting.", from: 66.9, until: 69.3 },
];

export const together = 69.5;
export const windowLine = 73;
export const drawS = 76;
export const land = 80;
export const tagline = 81;
export const call = 83;
export const wink = 86.5;
