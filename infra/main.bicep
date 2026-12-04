param location string = 'uksouth'
param cosmosAccountName string = 'cosmo-spotify'
param developerPrincipalId string

resource cosmos 'Microsoft.DocumentDB/databaseAccounts@2026-03-15' = {
  name: cosmosAccountName
  location: location

  kind: 'GlobalDocumentDB'

  properties: {
    databaseAccountOfferType: 'Standard'
    enableFreeTier: true
    capacity: {
      totalThroughputLimit: 1000
    }
    locations: [
      {
        locationName: location
        failoverPriority: 0 // 0 = the primary (and only) region
        isZoneRedundant: false // zone redundancy costs extra
      }
    ]
    enableMultipleWriteLocations: false
    enableAutomaticFailover: true
    minimalTlsVersion: 'Tls12'
    disableLocalAuth: true
    consistencyPolicy: {
      defaultConsistencyLevel: 'Session'
    }
    backupPolicy: {
      type: 'Periodic'
      periodicModeProperties: {
        backupIntervalInMinutes: 240 // a backup every 4 hours
        backupRetentionIntervalInHours: 8 // keep the last 8 hours (two backups, the free amount)
        backupStorageRedundancy: 'Local' // copies stay in UK South
      }
    }
  }
}
resource database 'Microsoft.DocumentDB/databaseAccounts/sqlDatabases@2026-03-15' = {
  parent: cosmos
  name: 'spotify' // must equal Cosmos:DatabaseName in appsettings

  properties: {
    resource: {
      id: 'spotify'
    }
    options: {
      throughput: 1000
    }
  }
}

resource container 'Microsoft.DocumentDB/databaseAccounts/sqlDatabases/containers@2026-03-15' = {
  parent: database
  name: 'app' // must equal Cosmos:ContainerName in appsettings

  properties: {
    resource: {
      id: 'app' // must be the same as `name`
      partitionKey: {
        paths: [
          '/spotifyUserId'
        ]
        kind: 'Hash'
      }

      // -1 means "TTL is switched on, but nothing expires unless the document says so".
      // OAuthState documents set their own ttl (a few minutes), so abandoned logins clean
      // themselves up. Leave this out and Cosmos ignores the per-document ttl entirely.
      defaultTtl: -1
    }
  }
}

resource apiIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2024-11-30' = {
  name: 'id-spotify-api'
  location: location
}

// Printed after each deploy. The clientId goes to the API as AZURE_CLIENT_ID in stage 5;
// the id (full resource ID) is how stage 5 attaches the identity to the Container App.
output apiIdentityClientId string = apiIdentity.properties.clientId
output apiIdentityId string = apiIdentity.id

resource dataContributor 'Microsoft.DocumentDB/databaseAccounts/sqlRoleDefinitions@2026-03-15' existing = {
  parent: cosmos
  name: '00000000-0000-0000-0000-000000000002' // Cosmos DB Built-in Data Contributor
}

// Cosmos's OWN role assignment (data plane), not an Azure RBAC one.
resource apiCosmosAccess 'Microsoft.DocumentDB/databaseAccounts/sqlRoleAssignments@2026-03-15' = {
  parent: cosmos
  name: guid(cosmos.id, apiIdentity.id, dataContributor.id)
  properties: {
    roleDefinitionId: dataContributor.id // which role
    principalId: apiIdentity.properties.principalId // who gets it
    scope: cosmos.id // where: the whole account
  }
}

resource developerCosmosAccess 'Microsoft.DocumentDB/databaseAccounts/sqlRoleAssignments@2026-03-15' = {
  parent: cosmos
  name: guid(cosmos.id, developerPrincipalId, dataContributor.id)
  properties: {
    roleDefinitionId: dataContributor.id
    principalId: developerPrincipalId
    scope: cosmos.id
  }
}

// ------------------------------------------------------------------------------------------------------------------------
//  Container Registry
// ------------------------------------------------------------------------------------------------------------------------

var suffix = uniqueString(resourceGroup().id)

var acrPullRoleId = '7f951dda-4ed3-4680-a7ca-43fe172d538d' //Acr role ID global to Azure

resource registry 'Microsoft.ContainerRegistry/registries@2026-09-01-preview' = {
  name: 'acrspotify${suffix}'
  location: location
  sku: {
    name: 'Basic'
  }
  properties: {
    adminUserEnabled: false //we are pulling with Identity instead of usign passwords
    roleAssignmentMode: 'LegacyRegistryPermissions'
  }
}

resource webIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2025-05-31-preview' = {
  name: 'id-spotify-web'
  location: location
}

resource apiAcrPull 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: registry
  name: guid(registry.id, apiIdentity.id, acrPullRoleId)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', acrPullRoleId)
    principalId: apiIdentity.properties.principalId
    principalType: 'ServicePrincipal' //to avoid "principal not found" error right after an identity is created
  }
}

resource webAcrPull 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: registry
  name: guid(registry.id, webIdentity.id, acrPullRoleId)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', acrPullRoleId)
    principalId: webIdentity.properties.principalId
    principalType: 'ServicePrincipal'
  }
}

output registryName string = registry.name
output registryLoginServer string = registry.properties.loginServer

// ------------------------------------------------------------------------------------------------------------------------
//  Logs and app running
// ------------------------------------------------------------------------------------------------------------------------

resource logs 'Microsoft.OperationalInsights/workspaces@2026-03-01' = {
  name: 'log-spotify'
  location: location
  properties: {
    sku: {
      name: 'PerGB2018'
    }
    retentionInDays: 30
    workspaceCapping: {
      dailyQuotaGb: json('0.15')
    }
  }
}

resource containerEnv 'Microsoft.App/managedEnvironments@2026-07-01' = {
  name: 'cae-spotify'
  location: location
  properties: {
    appLogsConfiguration: {
      destination: 'log-analytics'
      logAnalyticsConfiguration: {
        customerId: logs.properties.customerId
        sharedKey: logs.listKeys().primarySharedKey
      }
    }
    workloadProfiles: [
      {
        name: 'Consumption'
        workloadProfileType: 'Consumption'
      }
    ]
  }
}

// ------------------------------------------------------------------------------------------------------------------------
//  API 
// ------------------------------------------------------------------------------------------------------------------------

param spotifyClientId string

@secure()
param spotifyClientSecret string

param apiImageTag string

var webOrigin = 'https://spotify-web.${containerEnv.properties.defaultDomain}'
var redirectUrl = '${webOrigin}/api/auth/callback'

resource api 'Microsoft.App/containerApps@2026-07-01' = {
  name: 'spotify-api'
  location: location
  identity: {
    type: 'UserAssigned'
    userAssignedIdentities: {
      '${apiIdentity.id}': {}
    }
  }
  properties: {
    environmentId: containerEnv.id
    workloadProfileName: 'Consumption'
    configuration: {
      ingress: {
         // Internal: only apps inside cae-spotify can reach it. The internet can't.
        external: false
        targetPort: 8080
        // The web app calls http://spotify-api. That short name only works over plain HTTP:
        // without this the ingress answers with a redirect to HTTPS, and the web app's proxy
        // would pass that redirect to the browser. The traffic never leaves the environment.
        allowInsecure: true
      }
      registries: [
        {
          server: registry.properties.loginServer
          identity: apiIdentity.id
        }
      ]
      secrets: [
        {
          name: 'spotify-client-secret'
          value: spotifyClientSecret
        }
      ]
    }
    template: {
      containers: [
        {
          name: 'api'
          image: '${registry.properties.loginServer}/spotify-api:${apiImageTag}'
          resources: {
            cpu: json('0.25') // a quarter of a CPU
            memory: '0.5Gi'
          }
          // Each config key becomes an environment variable, with ':' written as '__'.
          env: [
            { name: 'AZURE_CLIENT_ID', value: apiIdentity.properties.clientId } // which identity DefaultAzureCredential uses
            { name: 'SpotifySettings__ClientId', value: spotifyClientId }
            { name: 'SpotifySettings__ClientSecret', secretRef: 'spotify-client-secret' } // secretRef, not value
            { name: 'SpotifySettings__RedirectUrl', value: redirectUrl }
            { name: 'Cosmos__Endpoint', value: cosmos.properties.documentEndpoint }
            { name: 'Frontend__BaseUrl', value: webOrigin }
            { name: 'Frontend__AllowedOrigins__0', value: webOrigin }
          ]
          probes: [
            {
              // The API checks Cosmos before it starts listening, so allow up to a minute
              // (10 tries, 6 seconds apart) before Azure declares the start failed.
              type: 'Startup'
              httpGet: {
                path: '/health'
                port: 8080
              }
              periodSeconds: 6
              failureThreshold: 10
            }
            {
              // Once started: restart the container if /health stops answering.
              type: 'Liveness'
              httpGet: {
                path: '/health'
                port: 8080
              }
              periodSeconds: 30
            }
          ]
        }
      ]
      scale: {
        minReplicas: 0 // scale to zero when idle: free, but the first request waits for a cold start
        maxReplicas: 1 // one copy: until stage 6 the key ring lives inside the container
      }
    }
  }
  // Bicep can't see that the app needs these permissions before it starts, so say so.
  dependsOn: [
    apiAcrPull
    apiCosmosAccess
  ]
}

output webUrl string = webOrigin
output spotifyRedirectUri string = redirectUrl

// ---------------------------------------------------------------------------------------------
// Web app
// ---------------------------------------------------------------------------------------------

param webImageTag string

resource web 'Microsoft.App/containerApps@2024-03-01' = {
  name: 'spotify-web' // must match the name used in webOrigin
  location: location
  identity: {
    type: 'UserAssigned'
    userAssignedIdentities: {
      '${webIdentity.id}': {} // its own identity, which can only pull images
    }
  }
  properties: {
    environmentId: containerEnv.id
    workloadProfileName: 'Consumption'
    configuration: {
      ingress: {
        external: true // the only public way in
        targetPort: 3000 // the port Next.js listens on
      }
      registries: [
        {
          server: registry.properties.loginServer
          identity: webIdentity.id
        }
      ]
    }
    template: {
      containers: [
        {
          name: 'web'
          image: '${registry.properties.loginServer}/spotify-web:${webImageTag}'
          resources: {
            cpu: json('0.25')
            memory: '0.5Gi'
          }
        }
      ]
      scale: {
        minReplicas: 0
        maxReplicas: 1
      }
    }
  }
  dependsOn: [
    webAcrPull
  ]
}
