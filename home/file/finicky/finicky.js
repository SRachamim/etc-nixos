// Finicky (the default browser handler) routes every opened link: work
// links go to the FundGuard Chrome profile, the rest to Chrome as usual.
// It covers links clicked in the terminal, other apps and `open <url>`.
// Deployed to ~/.finicky.js by home/darwin.nix.

const fundguard = { name: "Google Chrome", profile: "FundGuard" };

// Hostnames of work tools: exact names, or regexes for whole domains.
const workHosts = [
  "dev.azure.com",
  "fundguard.slack.com",
  /(^|\.)fundguard\.com$/,
  /\.visualstudio\.com$/,
  /(^|\.)datadoghq\.com$/,
];

const isWork = (url) =>
  workHosts.some((host) =>
    typeof host === "string" ? url.hostname === host : host.test(url.hostname),
  );

export default {
  defaultBrowser: "Google Chrome",
  handlers: [{ match: isWork, browser: fundguard }],
};
