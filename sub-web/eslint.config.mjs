import js from '@eslint/js'
import pluginVue from 'eslint-plugin-vue'
import babelParser from '@babel/eslint-parser'
import globals from 'globals'

const vueEssential =
  pluginVue.configs['flat/essential'] ?? pluginVue.configs.essential

const sharedRules = {
  'no-console': process.env.NODE_ENV === 'production' ? 'error' : 'off',
  'no-debugger': process.env.NODE_ENV === 'production' ? 'error' : 'off',
  'semi': 'off',
  'vue/multi-word-component-names': 'off'
}

const sharedGlobals = { ...globals.node, ...globals.browser }

export default [
  { ignores: ['dist/**', 'node_modules/**'] },
  js.configs.recommended,
  ...vueEssential,
  {
    // Plain JS sources: babel parser directly (legacy eslintrc parity).
    files: ['**/*.js'],
    languageOptions: {
      ecmaVersion: 'latest',
      sourceType: 'module',
      globals: sharedGlobals,
      parser: babelParser,
      parserOptions: { requireConfigFile: false }
    },
    rules: sharedRules
  },
  {
    // SFCs: keep vue-eslint-parser from the preset; delegate <script> to babel.
    files: ['**/*.vue'],
    languageOptions: {
      ecmaVersion: 'latest',
      sourceType: 'module',
      globals: sharedGlobals,
      parserOptions: {
        parser: babelParser,
        requireConfigFile: false
      }
    },
    rules: sharedRules
  }
]
