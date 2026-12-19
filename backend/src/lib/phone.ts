import { z } from "zod";

/**
 * Normalise a mobile number to E.164 (+<country><number>).
 * A bare 10-digit number gets the default country code (e.g. +91).
 * Returns null if it can't be a valid number.
 */
export function normalizePhone(raw: string, defaultCountryCode: string): string | null {
  let s = raw.trim().replace(/[\s\-().]/g, "");
  if (s.startsWith("00")) s = `+${s.slice(2)}`;
  if (!s.startsWith("+")) {
    // Drop a leading trunk 0 (e.g. 09876543210)
    if (/^0\d{10}$/.test(s)) s = s.slice(1);
    s = s.length === 10 ? `${defaultCountryCode}${s}` : `+${s}`;
  }
  return /^\+[1-9]\d{7,14}$/.test(s) ? s : null;
}

export const phoneSchema = (defaultCountryCode: string) =>
  z
    .string()
    .max(24)
    .transform((v, ctx) => {
      const p = normalizePhone(v, defaultCountryCode);
      if (!p) {
        ctx.addIssue({ code: "custom", message: "Enter a valid mobile number" });
        return z.NEVER;
      }
      return p;
    });

export const passwordSchema = z
  .string()
  .min(8, "Password must be at least 8 characters")
  .max(128)
  .regex(/[a-z]/, "Password needs a lowercase letter")
  .regex(/[A-Z]/, "Password needs an uppercase letter")
  .regex(/[0-9]/, "Password needs a digit");
