// vue-tsc alone accepts some newline-separated handlers that the Vue parser rejects.
import { readFileSync, readdirSync } from 'node:fs'
import { parse } from 'vue/compiler-sfc'
import { parse as parseTemplate } from '@vue/compiler-dom'

const files = readdirSync('src', { recursive: true }).filter((file) => file.endsWith('.vue'))
for (const filename of files) {
  try {
    const { descriptor, errors } = parse(readFileSync('src/' + filename, 'utf8'), { filename })
    if (errors.length) throw errors[0]
    if (descriptor.template) {
      parseTemplate(descriptor.template.content, { prefixIdentifiers: true, expressionPlugins: ['typescript'] })
    }
  } catch (error) {
    console.error(filename)
    throw error
  }
}
console.log('已解析 ' + files.length + ' 个 Vue 模板')
