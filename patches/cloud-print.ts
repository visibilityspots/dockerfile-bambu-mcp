// Cloud printing through the boocloud-bridge sidecar (estampo/boo-cloud).
//
// Why this exists: since the 2025 firmware the P1S refuses print.project_file over
// LAN MQTT from anything but an officially signed Bambu app (err_code 84033545,
// "signature verification failed"). The upstream printer_print_file therefore
// uploads fine and then never starts. The bridge wraps libbambu_networking.so and
// submits the job through Bambu Cloud, the same path the Bambu app uses, so the
// printer stays in cloud mode and the app keeps working.
//
// The bridge's HTTP API has no authentication. It shares this task's network
// namespace and listens on 127.0.0.1 only; never publish its port.
//
// Copied into src/tools/ by the Dockerfile; not part of upstream.
import type { Tool } from "@modelcontextprotocol/sdk/types.js";
import type { ToolModule } from "./tool-module.js";
import type { ToolContext } from "../tool-context.js";
import { ok } from "../tool-context.js";
import { readFile } from "fs/promises";
import path from "path";

// Every file the MCP can print lives on the volume mounted at /data.
const PRINT_ROOT = "/data";

export const tools: Tool[] = [
  {
    name: "cloud_print",
    description:
      "Start a print via Bambu Cloud (use this instead of printer_print_file, which the " +
      "firmware rejects over LAN). Takes a sliced .gcode.3mf from /data in this container. " +
      "The bridge maps filaments to AMS trays itself by filament type and colour, so slice " +
      "with the colour of the tray you want. Once started, the print cannot be paused or " +
      "stopped through this MCP: use the printer screen or the Bambu app.",
    inputSchema: {
      type: "object",
      properties: {
        local_path: {
          type: "string",
          description: "Path of the sliced .gcode.3mf under /data, e.g. /data/model.gcode.3mf",
        },
        project_name: {
          type: "string",
          description: "Name shown in the Bambu app (default: file name)",
        },
      },
      required: ["local_path"],
    },
  },
];

export function createHandlers(ctx: ToolContext) {
  return {
    cloud_print: async (args: { local_path: string; project_name?: string }) => {
      const file = path.resolve(args.local_path);
      if (!file.startsWith(PRINT_ROOT + "/")) {
        throw new Error(`local_path must be under ${PRINT_ROOT}/`);
      }
      if (!file.endsWith(".gcode.3mf")) {
        throw new Error("cloud_print needs a sliced .gcode.3mf");
      }
      const deviceId = ctx.getEnv("BAMBU_LAB_DEVICE_ID");
      if (!deviceId) throw new Error("BAMBU_LAB_DEVICE_ID is not set");
      const bridge = ctx.getEnv("BOOCLOUD_BRIDGE_URL") || "http://127.0.0.1:8765";

      const name = path.basename(file);
      const params = {
        device_id: deviceId,
        filename: name,
        project_name: args.project_name || name.replace(/\.gcode\.3mf$/, ""),
      };
      const form = new FormData();
      form.append("params", new Blob([JSON.stringify(params)], { type: "application/json" }));
      form.append("file", new Blob([await readFile(file)]), name);

      const res = await fetch(`${bridge}/print`, {
        method: "POST",
        body: form,
        signal: AbortSignal.timeout(300_000),
      });
      const body = await res.text();
      if (!res.ok) throw new Error(`bridge ${res.status}: ${body}`);

      // "sent" (return_code -1) means accepted by Bambu Cloud, awaiting the printer's
      // ack; that is success, not an error. Follow up with printer_get_status.
      return ok({ message: `Submitted via Bambu Cloud: ${name}`, bridge_response: JSON.parse(body) });
    },
  };
}

const cloudPrintModule: ToolModule = { tools, createHandlers };
export default cloudPrintModule;
