<script lang="ts">
  import Confirmation from './Confirmation.svelte'

  interface Props {
    email: string
    token: string
    confirmed: boolean
    signedIn: boolean
  }

  let { email, token, confirmed, signedIn }: Props = $props()
</script>

<Confirmation {email} {token} {confirmed} {signedIn} />
