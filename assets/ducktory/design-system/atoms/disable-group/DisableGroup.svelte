<script lang="ts">
  import type { HTMLFieldsetAttributes } from 'svelte/elements'

  let { children, ...rest }: HTMLFieldsetAttributes = $props()
</script>

<fieldset class="contents" {...rest}>
  {@render children?.()}
</fieldset>
