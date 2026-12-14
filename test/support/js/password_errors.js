import { passwordErrors } from '../../../assets/ducktory/views/account/passwordErrors.ts'

const rules = { min: 12, max: 72, tooShort: 'short', tooLong: 'long', mismatch: 'no' }

globalThis.check = (password, confirmation) =>
  JSON.stringify(passwordErrors(rules, { password, password_confirmation: confirmation }))
