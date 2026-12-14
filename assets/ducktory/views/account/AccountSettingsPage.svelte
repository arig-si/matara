<script lang="ts">
  import type { Live } from 'live_svelte'
  import { reply } from '../shared/reply'
  import type { FormProps } from '../shared/form.svelte'
  import AccountSettings from './AccountSettings.svelte'
  import type { PasswordRules } from './passwordErrors'

  let { currentEmail, emailEnabled, email, password, passwordRules, submitPassword, updatePasswordAction, live }: { currentEmail: string; emailEnabled: boolean; email: FormProps; password: FormProps; passwordRules: PasswordRules; submitPassword: boolean; updatePasswordAction: string; live?: Live } = $props()
</script>

<AccountSettings
  {currentEmail}
  {emailEnabled}
  {email}
  {password}
  {passwordRules}
  {submitPassword}
  {updatePasswordAction}
  onEmailChange={(values) => live?.pushEvent('validate_email', { user: values })}
  onEmailSubmit={(values) => reply(live, 'update_email', { user: values })}
  onPasswordSubmit={(values) => reply(live, 'update_password', { user: values })}
/>
