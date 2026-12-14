<script lang="ts">
  import { ButtonLink, InlineStack, Page, PageHeader } from '../../design-system'
  import { navigate } from '../shared/links'

  let { signedIn }: { signedIn: boolean } = $props()
</script>

<Page>
  <PageHeader title="Ducktory" description="Browse Floors and watch Work Orders progress through their Stations." />
  <InlineStack>
    {#if signedIn}
      <ButtonLink {...navigate('/dev/floors')}>Browse Floors</ButtonLink>
      <ButtonLink {...navigate('/dev/orders')} variant="outline">View Work Orders</ButtonLink>
    {:else}
      <ButtonLink {...navigate('/dev/users/log-in')}>Log in</ButtonLink>
    {/if}
  </InlineStack>
</Page>
