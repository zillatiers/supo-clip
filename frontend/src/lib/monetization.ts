export function parseFalseEnabled(value: string | undefined): boolean {
  return value?.trim().toLowerCase() === "false";
}

/**
 * Fork: billing UI only appears when the install is hosted AND billing was
 * explicitly opted into. A bare `NEXT_PUBLIC_SELF_HOST=false` stays free.
 */
export const monetizationEnabled =
  parseFalseEnabled(process.env.NEXT_PUBLIC_SELF_HOST) &&
  process.env.NEXT_PUBLIC_SUPOCLIP_ENABLE_BILLING?.trim().toLowerCase() === "true";
