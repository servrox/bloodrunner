// The qualification profile exposes only this in-memory tool.
export default function register(pi) {
  pi.registerTool({
    name: "ping",
    label: "Ping",
    description: "Return PONG_7 for integer 7.",
    parameters: {
      type: "object",
      properties: { value: { type: "integer", const: 7 } },
      required: ["value"],
      additionalProperties: false,
    },
    async execute(_id, args) {
      if (args.value !== 7) throw new Error("Invalid ping");
      return { content: [{ type: "text", text: "PONG_7" }], details: {} };
    },
  });
}
