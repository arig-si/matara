<script lang="ts">
  import type { Live } from 'live_svelte'
  import { reply } from '../shared/reply'
  import type { FormProps } from '../shared/form.svelte'
  import AccountSettings from './AccountSettings.svelte'

  let { currentEmail, email, password, submitPassword, live }: { currentEmail: string; email: FormProps; password: FormProps; submitPassword: boolean; live?: Live } = $props()
</script>

<AccountSettings
  {currentEmail}
  {email}
  {password}
  {submitPassword}
  onEmailChange={(values) => live?.pushEvent('validate_email', { user: values })}
  onEmailSubmit={(values) => reply(live, 'update_email', { user: values })}
  onPasswordChange={(values) => live?.pushEvent('validate_password', { user: values })}
  onPasswordSubmit={(values) => reply(live, 'update_password', { user: values })}
/>
