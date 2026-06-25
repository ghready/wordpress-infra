# Azure Developer CLI (azd) Bicep Starter

Deploying directly from local workstation using AZD UP 

# From GitHub Pipeline

Run the deployment-aca.yml workflow ensuring you've setup the connection to the Azure Subscription. You'll need to update the repo and environment secrets and have an Entra App Registration for the GitHub noting down the following. The GitHub App Registration will need `contributor` and `User Access Administrator` roles on the subscription as a minimum, and the ability to assign the `AcrPull` role.

```
AZURE_CLIENT_ID
AZURE_TENANT_ID
AZURE_SUBSCRIPTION_ID
```

The pipeline expects a GitHub Environment `wordpress-demo` with the following variables configured. 

```
AZURE_REGISTRY_NAME
AZURE_REGISTRY_RESOURCE_GROUP_NAME
AZURE_LOCATION
APP_NAME
```

We also need to specifiy a secret which will be used for the MySql Admin password

```
MYSQL_PASSWORD
```

An existing Azure Container Registry needs to be created before this pipeline is executed. 

For demo purposes you can create an Azure Container Registry using the Azure CLI 

```
az group create --name rg-acr-shared --location swedencentral
az acr create --name myacrname -g rg-acr-shared --sku basic
```




