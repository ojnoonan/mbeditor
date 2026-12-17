// Lazy OpenAPI bundle: monaco-yaml plus the three OpenAPI JSON Schemas, loaded
// on the first OpenAPI file (window.loadOpenApi) so monaco.js stays the same
// size. monaco-yaml takes the Monaco namespace as an argument, so it binds to
// the window.monaco the editor already uses.
import { configureMonacoYaml } from 'monaco-yaml';
import swagger2 from '@apidevtools/openapi-schemas/schemas/v2.0/schema.json';
import openapi30 from '@apidevtools/openapi-schemas/schemas/v3.0/schema.json';
import openapi31 from '@apidevtools/openapi-schemas/schemas/v3.1/schema.json';

export { configureMonacoYaml };
export const schemas = { '2.0': swagger2, '3.0': openapi30, '3.1': openapi31 };
