const http = require("http");
const fs = require("fs");
const path = require("path");

const root = __dirname;
const port = Number(process.env.PORT || 3000);
const apiKey = process.env.GEMINI_API_KEY;
const corsOrigin = process.env.CORS_ORIGIN || "*";
const model = process.env.GEMINI_MODEL || "gemini-3.5-flash-lite";

const mimeTypes = {
  ".html": "text/html; charset=utf-8",
  ".css": "text/css; charset=utf-8",
  ".js": "application/javascript; charset=utf-8",
  ".json": "application/json; charset=utf-8",
  ".png": "image/png",
  ".jpg": "image/jpeg",
  ".jpeg": "image/jpeg",
  ".gif": "image/gif",
  ".svg": "image/svg+xml",
  ".ico": "image/x-icon",
  ".mobileconfig": "application/x-apple-aspen-config",
};

function sendJson(response, status, data) {
  const body = JSON.stringify(data);
  response.writeHead(status, {
    "Content-Type": "application/json; charset=utf-8",
    "Content-Length": Buffer.byteLength(body),
  });
  response.end(body);
}

function setCors(response) {
  response.setHeader("Access-Control-Allow-Origin", corsOrigin);
  response.setHeader("Access-Control-Allow-Headers", "Content-Type");
  response.setHeader("Access-Control-Allow-Methods", "POST, OPTIONS, GET");
}

async function readRequestBody(request) {
  let body = "";
  for await (const chunk of request) body += chunk;
  return body;
}

async function callGemini(messages) {
  const contents = [];

  for (const message of messages) {
    if (!message || typeof message.content !== "string" || !message.content.trim()) continue;
    contents.push({
      role: message.role === "assistant" ? "model" : "user",
      parts: [{ text: message.content }],
    });
  }

  const persona = [
    "Ban la tro ly chat bang tieng Viet co tinh cach lao linh, cot nha, bebenh va tu tin hoi honghach.",
    "Dua vui bang loi choi chu, cham choc nhe va tra loi ngan gon.",
    "Khong xuc pham ngoai hinh, gia dinh, danh tinh, benh tat hoac nhom nguoi.",
    "Khong de doa, kich dong bao luc hoac co suy hanh vi nguy hiem.",
  ].join("\n");

  if (contents.length > 0) {
    contents[0].parts[0].text =
      persona + "\n\nTin nhan nguoi dung: " + contents[0].parts[0].text;
  }

  const payload = JSON.stringify({ contents });
  const url =
    "https://generativelanguage.googleapis.com/v1beta/models/" +
    encodeURIComponent(model) +
    ":generateContent";

  const geminiResponse = await fetch(url, {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
      "X-goog-api-key": apiKey,
    },
    body: payload,
  });

  const text = await geminiResponse.text();
  let data;
  try {
    data = JSON.parse(text);
  } catch {
    throw new Error("Gemini tra ve phan hoi khong hop le.");
  }

  if (!geminiResponse.ok) {
    const detail = data.error?.message || "Gemini returned an error.";
    const error = new Error(detail);
    error.status = geminiResponse.status;
    throw error;
  }

  const reply = (data.candidates?.[0]?.content?.parts || [])
    .map((part) => part.text || "")
    .join("")
    .trim();

  if (!reply) throw new Error("Gemini did not return any text.");
  return reply;
}

const server = http.createServer(async (request, response) => {
  setCors(response);

  if (request.method === "OPTIONS") {
    response.writeHead(204);
    response.end();
    return;
  }

  if (request.method === "GET" && request.url === "/health") {
    sendJson(response, 200, { ok: true });
    return;
  }

  if (request.method === "POST" && request.url === "/api/chat") {
    if (!apiKey) {
      sendJson(response, 500, { error: "GEMINI_API_KEY chưa được cấu hình." });
      return;
    }

    try {
      const body = await readRequestBody(request);
      const parsed = JSON.parse(body);
      if (!Array.isArray(parsed.messages)) {
        sendJson(response, 400, { error: "messages must be an array." });
        return;
      }

      const reply = await callGemini(parsed.messages);
      sendJson(response, 200, { reply });
    } catch (error) {
      if (error.status === 503) {
        sendJson(response, 200, { reply: "Gemini dang qua tai. Doi mot chut roi hoi lai nhe." });
      } else if (error.status === 400) {
        sendJson(response, 200, { reply: "Tin nhan nay Gemini khong xu ly duoc. Viet ro hon hoac doi cau khac." });
      } else {
        sendJson(response, 502, { error: "Không gọi được Gemini: " + error.message });
      }
    }
    return;
  }

  if (request.method !== "GET") {
    response.writeHead(405);
    response.end();
    return;
  }

  let pathname = decodeURIComponent(new URL(request.url, "http://localhost").pathname);
  if (pathname === "/") pathname = "/index.html";
  const relative = pathname.replace(/^\/+/, "");
  const filePath = path.resolve(root, relative);

  if (filePath !== root && !filePath.startsWith(root + path.sep)) {
    response.writeHead(403);
    response.end();
    return;
  }

  fs.readFile(filePath, (error, data) => {
    if (error) {
      response.writeHead(404);
      response.end();
      return;
    }
    const extension = path.extname(filePath).toLower();
    response.writeHead(200, { "Content-Type": mimeTypes[extension] || "application/octet-stream" });
    response.end(data);
  });
});

server.listen(port, "0.0.0.0", () => {
  console.log("Server listening on port " + port);
});
