import path from "node:path";
import * as dotenv from "dotenv";
import { reactRouter } from "@react-router/dev/vite";
import { defineConfig } from "vite";
import tsconfigPaths from "vite-tsconfig-paths";

dotenv.config({ path: path.resolve(__dirname, ".env") });

// Expose only vars starting with VITE_
const viteEnv = Object.keys(process.env)
  .filter((k) => k.startsWith("VITE_"))
  .reduce<Record<string, string>>((a, k) => {
    a[k] = process.env[k] ?? "";
    return a;
  }, {});

export default defineConfig(({ isSsrBuild }) => ({
  define: {
    "process.env": JSON.stringify(viteEnv),
  },
  build: {
    assetsInlineLimit: 4096,
    ...(!isSsrBuild
      ? {
          rolldownOptions: {
            output: {
              codeSplitting: {
                minSize: 25_000,
                groups: [
                  {
                    name: "react-vendor",
                    priority: 60,
                    test: /node_modules[\\/](react|react-dom|react-router|scheduler|mobx|mobx-react|mobx-utils|swr|axios|next-themes)[\\/]/,
                  },
                  {
                    name: "ui-vendor",
                    priority: 55,
                    test: /node_modules[\\/](@base-ui|@floating-ui|lucide-react|@makeplane[\\/]propel|cmdk|date-fns|lodash-es|clsx|tailwind-merge|class-variance-authority)[\\/]/,
                  },
                  {
                    name: "i18n-core",
                    priority: 52,
                    test: /node_modules[\\/](i18next|react-i18next|i18next-icu|i18next-resources-to-backend)[\\/]|packages[\\/]i18n[\\/](dist|src)[\\/](?!locales[\\/](?!en[\\/]))/,
                  },
                  {
                    name: "plane-packages",
                    priority: 50,
                    test: /packages[\\/](constants|types|utils|hooks|services|shared-state)[\\/]|packages[\\/]blocks[\\/](?!.*chart)/,
                  },
                  {
                    name: "app-core",
                    priority: 40,
                    minShareCount: 2,
                    test: /apps[\\/]web[\\/](store|services|helpers|lib|layouts|hooks[\\/](?!(use-parse-editor-content|use-page-fallback))|components[\\/](common|ui|icons|dropdowns|navigation|workspace|home|account|auth)[\\/])/,
                  },
                  {
                    name: "editor-collab",
                    priority: 25,
                    test: /node_modules[\\/](@tiptap|prosemirror|yjs|y-|@hocuspocus|lowlight|highlight\.js|tiptap-markdown|happy-dom|jsx-dom-cjs)|packages[\\/]editor[\\/]/,
                  },
                  {
                    name: "charts-pdf",
                    priority: 20,
                    test: /node_modules[\\/](recharts|d3-|@react-pdf|pdf-parse|emoji-picker-react)|packages[\\/]blocks[\\/].*chart/,
                  },
                ],
              },
            },
          },
        }
      : {}),
  },
  plugins: [reactRouter(), tsconfigPaths({ projects: [path.resolve(__dirname, "tsconfig.json")] })],
  resolve: {
    alias: {
      // Next.js compatibility shims used within web
      "next/link": path.resolve(__dirname, "app/compat/next/link.tsx"),
      "next/navigation": path.resolve(__dirname, "app/compat/next/navigation.ts"),
      "next/script": path.resolve(__dirname, "app/compat/next/script.tsx"),
    },
    dedupe: ["react", "react-dom"],
  },
  server: {
    host: "127.0.0.1",
  },
  // No SSR-specific overrides needed; alias resolves to ESM build
}));
