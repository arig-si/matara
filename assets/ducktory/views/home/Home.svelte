<script lang="ts">
  import { ButtonLink, InlineStack, Page, PageHeader } from '../../design-system'
  import { navigate } from '../shared/links'

  interface Props {
    signedIn: boolean
    floorsHref: string
    ordersHref: string
    logInHref: string
  }

  let { signedIn, floorsHref, ordersHref, logInHref }: Props = $props()
</script>

<Page>
  <PageHeader title="Ducktory" description="Browse Floors and watch Work Orders progress through their Stations." />
  <InlineStack>
    {#if signedIn}
      <ButtonLink {...navigate(floorsHref)}>Browse Floors</ButtonLink>
      <ButtonLink {...navigate(ordersHref)} variant="outline">View Work Orders</ButtonLink>
    {:else}
      <ButtonLink {...navigate(logInHref)}>Log in</ButtonLink>
    {/if}
  </InlineStack>
</Page>
