const { createServer } = require("node:http");

module.exports = function createPacServer(getSettings) {
  return createServer((request, response) => {
    if (!request.url.split("?", 1)[0].endsWith("/pac")) {
      response.writeHead(404).end();
      return;
    }

    const { port, template } = getSettings();
    if (!port) {
      response.writeHead(404).end();
      return;
    }

    response.setHeader("Content-Type", "application/x-ns-proxy-autoconfig");
    response.end(template.replace(/%mixed-port%/g, String(port)));
  });
};
