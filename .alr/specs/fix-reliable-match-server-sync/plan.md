# Spec ALPHA — Corrección de Sincronización Confiable de Partidas al Servidor

## Diagnóstico

1. **`backend/src/repositories/leagueRepository.js`:** `findById` consulta `{ $or: [{ _id }, { id }] }`, pero las escrituras filtraban solo `{ _id: leagueId }`. Ante documentos con `_id` distinto de `id` (como `ObjectId`), `recordMatchAtomic` obtenía `matchedCount === 0` y devolvía un falso `201 Created` sin guardar la partida en MongoDB. Además claves con `.` o `$` rompían `$set`/`$inc`.
2. **`backend/src/validation/leagueSchemas.js`:** `toMemberList` rechazaba `team1Members: []` sin caer al `allowLegacyFallback` sobre `team1DisplayName`, devolviendo `400` en `/sync`.
3. **`lib/services/league_service.dart` & `ApiClient`:** `_syncLeagueWithServer` hacía fallback silencioso a `GET /api/leagues/:id` devolviendo `true` ("Conectado y sincronizado") tras fallos `401`/`400`/`429`, descartaba códigos/mensajes reales de error, no persistía `_pendingSyncLeagueIds` en disco ni ofrecía forma de corregir el PIN sin borrar la liga local.
4. **`lib/screens/league/global_ranking_screen.dart`:** El ranking mensual mostraba la versión vieja del servidor aunque hubiera partidas locales pendientes de subir.

## Criterios de Aceptación (`GIVEN / WHEN / THEN`)

- **GIVEN** una liga en MongoDB con `_id` distinto de `id`, **WHEN** se registra una partida o se sincroniza, **THEN** se resuelve y actualiza ese documento real (sin duplicar ni devolver falso `201`).
- **GIVEN** un error `401`/`400`/`429` o red caída al sincronizar o registrar partida en Flutter, **WHEN** responde el servidor, **THEN** `LeagueService` marca la liga como pendiente (persistido en `SharedPreferences`), conserva el error real, detiene el polling repetitivo en `401`, y muestra alerta accionable en UI (con diálogo para corregir PIN sin perder partidas locales).
- **GIVEN** ligas existentes en Atlas y datos locales en dispositivos, **WHEN** se despliegan ambos cambios, **THEN** cero pérdida de datos en producción ni ruptura de contratos `/api/*`.
