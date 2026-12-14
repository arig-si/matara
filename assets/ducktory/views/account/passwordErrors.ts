export interface PasswordRules {
  min: number
  max: number
  tooShort: string
  tooLong: string
  mismatch: string
}

export function passwordErrors(rules: PasswordRules, values: Record<string, string>) {
  const length = [...values.password].length
  return {
    password: length < rules.min ? rules.tooShort : length > rules.max ? rules.tooLong : undefined,
    password_confirmation: values.password_confirmation === values.password ? undefined : rules.mismatch,
  }
}
