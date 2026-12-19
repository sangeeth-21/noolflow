import { zValidator } from "@hono/zod-validator";
import type { z } from "zod";

/** JSON body validation that returns the first problem as a clean 400. */
export const validate = <T extends z.ZodType>(schema: T) =>
  zValidator("json", schema, (result, c) => {
    if (!result.success) {
      return c.json({ error: "validation_error", message: result.error.issues[0]?.message ?? "Invalid input" }, 400);
    }
  });
