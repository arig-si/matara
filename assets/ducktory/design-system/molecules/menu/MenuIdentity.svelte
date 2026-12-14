<script lang="ts">
  import { MenuGroupLabel as Base } from '@ui-sdk/svelte/menu'

  let { name }: { name: string } = $props()
</script>

<Base class="max-w-[17.25rem] px-2.5 pt-2 pb-1 text-xs font-semibold text-muted-foreground wrap-anywhere">{name}</Base>
