import Foundation
import StatCore

/// Provides the OpenAPI 3.1.0 specification describing the StatNext local API.
public enum OpenAPISpec {
    private static let cachedJSONData: Data = {
        let moduleIDs = ModuleID.allCases.map(\.rawValue)
        let bearerSecurity: [[String: Any]] = [["bearerAuth": []]]
        let errorResponse: [String: Any] = [
            "content": [
                "application/json": [
                    "schema": ["$ref": "#/components/schemas/ErrorResponse"],
                ],
            ],
        ]

        let unauthorizedResponse = errorResponse.merging(["description": "Missing or invalid bearer token."]) { _, new in new }
        let notFoundResponse = errorResponse.merging(["description": "Requested resource not found."]) { _, new in new }
        let badRequestResponse = errorResponse.merging(["description": "Invalid query parameter or request."]) { _, new in new }

        let spec: [String: Any] = [
            "openapi": "3.1.0",
            "info": [
                "title": "StatNext Local Telemetry API",
                "version": "1.0.0",
                "description": "Zero-dependency local observability API exposed by StatNext over a permission-restricted Unix domain socket and optional loopback HTTP (127.0.0.1).",
                "license": ["name": "MIT"],
            ],
            "servers": [
                [
                    "url": "http://127.0.0.1:9108",
                    "description": "Default loopback HTTP listener (optional, configurable port).",
                ],
            ],
            "components": [
                "securitySchemes": [
                    "bearerAuth": [
                        "type": "http",
                        "scheme": "bearer",
                        "description": "Optional bearer token required on all endpoints except /v1/health when configured.",
                    ],
                ],
                "schemas": [
                    "HealthResponse": [
                        "type": "object",
                        "required": ["status", "version", "timestamp"],
                        "properties": [
                            "status": ["type": "string", "const": "ok"],
                            "version": ["type": "string", "example": "1.0.0"],
                            "timestamp": ["type": "number", "description": "Unix epoch timestamp in seconds."],
                        ],
                    ],
                    "ErrorResponse": [
                        "type": "object",
                        "required": ["error"],
                        "properties": [
                            "error": ["type": "string"],
                        ],
                    ],
                    "ModuleID": [
                        "type": "string",
                        "enum": moduleIDs,
                    ],
                    "TelemetrySnapshot": [
                        "type": "object",
                        "required": ["timestamp", "hostname", "macModel", "osVersion", "architecture"],
                        "properties": [
                            "timestamp": ["type": "number"],
                            "hostname": ["type": "string"],
                            "macModel": ["type": "string"],
                            "osVersion": ["type": "string"],
                            "architecture": ["type": "string"],
                            "cpu": ["type": ["object", "null"]],
                            "gpu": ["type": ["object", "null"]],
                            "ram": ["type": ["object", "null"]],
                            "disk": ["type": ["object", "null"]],
                            "net": ["type": ["object", "null"]],
                            "battery": ["type": ["object", "null"]],
                            "sensors": ["type": ["object", "null"]],
                            "clock": ["type": ["object", "null"]],
                            "bluetooth": ["type": ["object", "null"]],
                        ],
                    ],
                    "HistoryBucket": [
                        "type": "object",
                        "required": ["timestamp", "mean", "minimum", "maximum", "samples"],
                        "properties": [
                            "timestamp": ["type": "number"],
                            "mean": ["type": "number"],
                            "minimum": ["type": "number"],
                            "maximum": ["type": "number"],
                            "samples": ["type": "integer"],
                        ],
                    ],
                    "HistorySeriesInfo": [
                        "type": "object",
                        "required": ["module", "id", "name", "unit"],
                        "properties": [
                            "module": ["type": "string"],
                            "id": ["type": "string"],
                            "name": ["type": "string"],
                            "unit": ["type": "string"],
                        ],
                    ],
                    "OTLPExportMetricsServiceRequest": [
                        "type": "object",
                        "required": ["resourceMetrics"],
                        "properties": [
                            "resourceMetrics": [
                                "type": "array",
                                "items": ["type": "object"],
                            ],
                        ],
                    ],
                ],
            ],
            "paths": [
                "/v1/health": [
                    "get": [
                        "operationId": "getHealth",
                        "summary": "Liveness and readiness check",
                        "description": "Always accessible without bearer authentication.",
                        "responses": [
                            "200": [
                                "description": "Server is healthy.",
                                "content": [
                                    "application/json": [
                                        "schema": ["$ref": "#/components/schemas/HealthResponse"],
                                    ],
                                ],
                            ],
                        ],
                    ],
                ],
                "/metrics": [
                    "get": [
                        "operationId": "getMetrics",
                        "summary": "Scrape Prometheus or OpenMetrics 1.0 metrics",
                        "description": "Supports Accept: application/openmetrics-text negotiation or ?openmetrics=1 for OpenMetrics 1.0 output.",
                        "security": bearerSecurity,
                        "parameters": [
                            [
                                "name": "openmetrics",
                                "in": "query",
                                "required": false,
                                "description": "Set to 1 or true to force OpenMetrics 1.0 format.",
                                "schema": ["type": "string"],
                            ],
                        ],
                        "responses": [
                            "200": [
                                "description": "Metrics exposition payload.",
                                "content": [
                                    "text/plain": ["schema": ["type": "string"]],
                                    "application/openmetrics-text": ["schema": ["type": "string"]],
                                ],
                            ],
                            "401": unauthorizedResponse,
                        ],
                    ],
                ],
                "/v1/otlp/metrics": [
                    "get": [
                        "operationId": "getOTLPMetrics",
                        "summary": "Export current metrics in OpenTelemetry OTLP/HTTP JSON format",
                        "security": bearerSecurity,
                        "responses": [
                            "200": [
                                "description": "OTLP ExportMetricsServiceRequest JSON payload.",
                                "content": [
                                    "application/json": [
                                        "schema": ["$ref": "#/components/schemas/OTLPExportMetricsServiceRequest"],
                                    ],
                                ],
                            ],
                            "401": unauthorizedResponse,
                        ],
                    ],
                ],
                "/openapi.json": [
                    "get": [
                        "operationId": "getOpenAPISpec",
                        "summary": "Retrieve this OpenAPI 3.1.0 document",
                        "security": bearerSecurity,
                        "responses": [
                            "200": [
                                "description": "OpenAPI 3.1.0 specification JSON.",
                                "content": [
                                    "application/json": ["schema": ["type": "object"]],
                                ],
                            ],
                            "401": unauthorizedResponse,
                        ],
                    ],
                ],
                "/v1/snapshot": [
                    "get": [
                        "operationId": "getSnapshot",
                        "summary": "Get full telemetry snapshot",
                        "security": bearerSecurity,
                        "responses": [
                            "200": [
                                "description": "Latest TelemetrySnapshot JSON.",
                                "content": [
                                    "application/json": [
                                        "schema": ["$ref": "#/components/schemas/TelemetrySnapshot"],
                                    ],
                                ],
                            ],
                            "401": unauthorizedResponse,
                        ],
                    ],
                ],
                "/v1/modules/{id}": [
                    "get": [
                        "operationId": "getModule",
                        "summary": "Get telemetry snapshot for a single module",
                        "security": bearerSecurity,
                        "parameters": [
                            [
                                "name": "id",
                                "in": "path",
                                "required": true,
                                "description": "Module identifier.",
                                "schema": ["$ref": "#/components/schemas/ModuleID"],
                            ],
                        ],
                        "responses": [
                            "200": [
                                "description": "Module telemetry JSON object.",
                                "content": [
                                    "application/json": ["schema": ["type": "object"]],
                                ],
                            ],
                            "401": unauthorizedResponse,
                            "404": notFoundResponse,
                        ],
                    ],
                ],
                "/v1/history": [
                    "get": [
                        "operationId": "getHistory",
                        "summary": "Query rolled-up historical metric buckets",
                        "security": bearerSecurity,
                        "parameters": [
                            [
                                "name": "module",
                                "in": "query",
                                "required": true,
                                "description": "Module identifier.",
                                "schema": ["$ref": "#/components/schemas/ModuleID"],
                            ],
                            [
                                "name": "metric",
                                "in": "query",
                                "required": true,
                                "description": "Metric series identifier.",
                                "schema": ["type": "string"],
                            ],
                            [
                                "name": "range",
                                "in": "query",
                                "required": false,
                                "description": "Lookback window in seconds (default 3600).",
                                "schema": ["type": "number", "default": 3600, "minimum": 1],
                            ],
                        ],
                        "responses": [
                            "200": [
                                "description": "Ordered array of historical buckets.",
                                "content": [
                                    "application/json": [
                                        "schema": [
                                            "type": "array",
                                            "items": ["$ref": "#/components/schemas/HistoryBucket"],
                                        ],
                                    ],
                                ],
                            ],
                            "400": badRequestResponse,
                            "401": unauthorizedResponse,
                        ],
                    ],
                ],
                "/v1/history/series": [
                    "get": [
                        "operationId": "getHistorySeries",
                        "summary": "List available historical metric series",
                        "security": bearerSecurity,
                        "parameters": [
                            [
                                "name": "module",
                                "in": "query",
                                "required": false,
                                "description": "Optional module filter.",
                                "schema": ["$ref": "#/components/schemas/ModuleID"],
                            ],
                        ],
                        "responses": [
                            "200": [
                                "description": "Array of available metric series descriptors.",
                                "content": [
                                    "application/json": [
                                        "schema": [
                                            "type": "array",
                                            "items": ["$ref": "#/components/schemas/HistorySeriesInfo"],
                                        ],
                                    ],
                                ],
                            ],
                            "401": unauthorizedResponse,
                        ],
                    ],
                ],
                "/v1/stream": [
                    "get": [
                        "operationId": "streamSnapshots",
                        "summary": "Stream live telemetry snapshots via Server-Sent Events",
                        "description": "Emits event: snapshot frames with JSON TelemetrySnapshot payloads whenever updated.",
                        "security": bearerSecurity,
                        "responses": [
                            "200": [
                                "description": "Server-Sent Events stream.",
                                "content": [
                                    "text/event-stream": ["schema": ["type": "string"]],
                                ],
                            ],
                            "401": unauthorizedResponse,
                        ],
                    ],
                ],
            ],
        ]

        return (try? JSONSerialization.data(withJSONObject: spec, options: [.prettyPrinted, .sortedKeys]))
            ?? Data("{}".utf8)
    }()

    public static func jsonData() -> Data {
        cachedJSONData
    }
}
