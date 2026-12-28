import { existsSync } from 'node:fs';
import { crearApp } from './src/app.js';
import { leerConfig } from './src/config.js';

if (existsSync('.env')) process.loadEnvFile('.env');

let config;
try {
  config = leerConfig();
} catch (e) {
  console.error(`Configuración no válida. ${e.message}. Consulta .env.example.`);
  process.exit(1);
}

const servidor = crearApp(config).listen(config.puerto, config.host, (error) => {
  if (error) {
    console.error(`No se pudo abrir el puerto ${config.puerto}: ${error.message}`);
    process.exit(1);
  }
  console.log(`Portal en http://${config.host}:${config.puerto} (${config.modo === 'apim' ? 'a través del APIM' : 'directo a cada servicio'})`);
});
for (const s of ['SIGTERM', 'SIGINT']) process.on(s, () => { servidor.close(); servidor.closeAllConnections(); });
