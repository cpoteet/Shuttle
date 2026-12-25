// Every time in the film, in beats. The picture and the music both read this file.
export const BPM = 112;
export const BEAT = 60 / BPM;
export const END = 72;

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

export const answers = [
  { thread: 0, session: "storefront", from: 32, press: 36, to: 38, key: "1", says: "Read it. Allow it." },
  { thread: 1, session: "api", from: 38, press: 40, to: 42, key: "2", says: "Pick one." },
  { thread: 2, session: "web-app", from: 42, tab: 43, types: 44, press: 48, to: 49, key: "return", says: "Or say no." },
  { thread: 3, session: "ingest", from: 49, press: 52, to: 53.5, key: "1", says: "Next!" },
];

export const together = 53.5;
export const windowLine = 57;
export const drawS = 60;
export const land = 64;
export const tagline = 65;
export const call = 67;
export const wink = 70.5;
