# 自定义漫画源

## 简介

自v3.0.0版本, app允许添加自定义漫画源, 自定义漫画源通过JS语言向APP提供配置, 使用QuickJS引擎

v3.1.0版本对自定义漫画源功能进行了大幅改造

## 编写自定义漫画源

在[这里](https://github.com/wgh136/pica_configs/blob/master/template.js)下载模板

模板中有详细的注释, 没必要在这里重复说明

### 章节评论

源解析器和阅读器章节面板支持两个独立的可选函数。声明章节加载能力才显示当前章节评论入口；未声明章节发送能力时只读，不借用普通发送接口。两项不声明或不是函数时视为不支持；旧 `comic.loadComments(id, subId, page, replyTo)` 与 `comic.sendComment(...)` 保持原义，普通 subId 不会被改作章节 ID。

| 函数 | 参数与返回 |
| --- | --- |
| `comic.loadChapterComments(comicId, epId, page, replyTo)` | 作品 ID、稳定章节 ID、从 1 开始的页码及可空的回复 ID；返回 `{ comments: [...], maxPage: 3 }`，未知总页数时可省略 `maxPage` |
| `comic.sendChapterComment(comicId, epId, content, replyTo)` | 作品 ID、稳定章节 ID、非空白内容及可空的回复 ID；正常结束视为成功，也可返回 `true`，明确返回 `false` 或抛错视为失败 |

评论至少包含字符串 `content`；`userName`、`avatar`、`time` 为可选字符串，`replyCount` 为可选非负整数，`id` 为可选字符串或整数。`comments: []` 是合法空结果，`maxPage: 0` 只用于空结果；缺失评论列表或结构错误不是成功空页。失败应抛错，不能把网络错误转换成空评论。

调用绑定声明该能力的源实例，移除或同 key 替换后旧调用失效。`epId` 使用当前章节映射的稳定键，章节标题和倒序展示不影响参数；回复沿用作品及章节范围，缺失或空白评论 ID 不开放回复线程。完整接入顺序及验收见[评论方案](source-comments.md)。

## API

所有的API都可以在本项目`/assets/init.js`中找到

### 网络

发起Http请求, 获取和修改Cookie

App会自动处理网络请求中的Cookie, 使用`Network`对象提供的方法可以获取和修改Cookie

对于Http请求:

所有的`data`均为任意类型

返回值为如下结构, 其中body的类型取决于调用的方法, 使用`fetchBytes`方法其类型为`ArrayBuffer`, 其他方法均为string
```
{
      "status": number,
      "headers": Object,
      "body": string | ArrayBuffer,
      "error": string?,
      "errorType": string?,
}
```

`errorType` is an additive diagnostic field. Existing sources may continue to
check `error`; new sources can use one of `cancelled`, `timeout`, `connection`,
`tls`, `authentication`, `rateLimited`, `server`, `client`,
`responseTooLarge`, `circuitOpen`, `parse`, or `unknown`. Requests from the
same source/host share a bounded concurrency budget, minimum interval,
idempotent GET/HEAD retry, response-size limit, and circuit breaker. A source
must treat `circuitOpen` and `rateLimited` as retryable later rather than
spinning in a tight loop; POST/PUT/PATCH/DELETE are never replayed by the
transport.

```js
let Network = {
    /**
     * Sends an HTTP request.
     * @param {string} method - The HTTP method (e.g., GET, POST, PUT, PATCH, DELETE).
     * @param {string} url - The URL to send the request to.
     * @param {Object} headers - The headers to include in the request.
     * @param data - The data to send with the request.
     * @returns {Promise<ArrayBuffer>} The response from the request.
     */
    async fetchBytes(method, url, headers, data) {...},
    
    /**
     * Sends an HTTP request.
     * @param {string} method - The HTTP method (e.g., GET, POST, PUT, PATCH, DELETE).
     * @param {string} url - The URL to send the request to.
     * @param {Object} headers - The headers to include in the request.
     * @param data - The data to send with the request.
     * @returns {Promise<Object>} The response from the request.
     */
    async sendRequest(method, url, headers, data) {...},

    /**
     * Sends an HTTP GET request.
     * @param {string} url - The URL to send the request to.
     * @param {Object} headers - The headers to include in the request.
     * @returns {Promise<Object>} The response from the request.
     */
    async get(url, headers) {...},

    /**
     * Sends an HTTP POST request.
     * @param {string} url - The URL to send the request to.
     * @param {Object} headers - The headers to include in the request.
     * @param data - The data to send with the request.
     * @returns {Promise<Object>} The response from the request.
     */
    async post(url, headers, data) {...},

    /**
     * Sends an HTTP PUT request.
     * @param {string} url - The URL to send the request to.
     * @param {Object} headers - The headers to include in the request.
     * @param data - The data to send with the request.
     * @returns {Promise<Object>} The response from the request.
     */
    async put(url, headers, data) {...},

    /**
     * Sends an HTTP PATCH request.
     * @param {string} url - The URL to send the request to.
     * @param {Object} headers - The headers to include in the request.
     * @param data - The data to send with the request.
     * @returns {Promise<Object>} The response from the request.
     */
    async patch(url, headers, data) {...},

    /**
     * Sends an HTTP DELETE request.
     * @param {string} url - The URL to send the request to.
     * @param {Object} headers - The headers to include in the request.
     * @returns {Promise<Object>} The response from the request.
     */
    async delete(url, headers) {...},

    /**
     * Sets cookies for a specific URL.
     * @param {string} url - The URL to set the cookies for.
     * @param {Cookie[]} cookies - The cookies to set.
     */
    setCookies(url, cookies) {...},

    /**
     * Retrieves cookies for a specific URL.
     * @param {string} url - The URL to get the cookies from.
     * @returns {Promise<Cookie[]>} The cookies for the given URL.
     */
    getCookies(url) {...},

    /**
     * Deletes cookies for a specific URL.
     * @param {string} url - The URL to delete the cookies from.
     */
    deleteCookies(url) {...},
};
```

### 数据处理

此部分包含编码, 解码, 散列, 解密

```js
/// encode, decode, hash, decrypt
let Convert = {
    /**
     * @param {ArrayBuffer} value
     * @returns {string}
     */
    encodeBase64: (value) => {...},

    /**
     * @param {string} value
     * @returns {ArrayBuffer}
     */
    decodeBase64: (value) => {...},

    /**
     * @param {ArrayBuffer} value
     * @returns {ArrayBuffer}
     */
    md5: (value) => {...},

    /**
     * @param {ArrayBuffer} value
     * @returns {ArrayBuffer}
     */
    sha1: (value) => {...},

    /**
     * @param {ArrayBuffer} value
     * @returns {ArrayBuffer}
     */
    sha256: (value) => {...},

    /**
     * @param {ArrayBuffer} value
     * @returns {ArrayBuffer}
     */
    sha512: (value) => {...},

    /**
     * @param {ArrayBuffer} value
     * @param {ArrayBuffer} key
     * @returns {ArrayBuffer}
     */
    decryptAesEcb: (value, key) => {...},

    /**
     * @param {ArrayBuffer} value
     * @param {ArrayBuffer} key
     * @param {ArrayBuffer} iv
     * @returns {ArrayBuffer}
     */
    decryptAesCbc: (value, key, iv) => {...},

    /**
     * @param {ArrayBuffer} value
     * @param {ArrayBuffer} key
     * @param {number} blockSize
     * @returns {ArrayBuffer}
     */
    decryptAesCfb: (value, key, blockSize) => {...},

    /**
     * @param {ArrayBuffer} value
     * @param {ArrayBuffer} key
     * @param {number} blockSize
     * @returns {ArrayBuffer}
     */
    decryptAesOfb: (value, key, blockSize) => {...},

    /**
     * @param {ArrayBuffer} value
     * @param {ArrayBuffer} key
     * @returns {ArrayBuffer}
     */
    decryptRsa: (value, key) => {...}
}
```

### Html解析

通过与dart端交互的方式解析html

```js
/**
 * HtmlDocument class for parsing HTML and querying elements.
 */
class HtmlDocument {
    static _key = 0;

    key = 0;

    /**
     * Constructor for HtmlDocument.
     * @param {string} html - The HTML string to parse.
     */
    constructor(html) {...}

    /**
     * Query a single element from the HTML document.
     * @param {string} query - The query string.
     * @returns {HtmlDom} The first matching element.
     */
    querySelector(query) {...}

    /**
     * Query all matching elements from the HTML document.
     * @param {string} query - The query string.
     * @returns {HtmlDom[]} An array of matching elements.
     */
    querySelectorAll(query) {...}
}

/**
 * HtmlDom class for interacting with HTML elements.
 */
class HtmlDom {
    key = 0;

    /**
     * Constructor for HtmlDom.
     * @param {number} k - The key of the element.
     */
    constructor(k) {
        this.key = k;
    }

    /**
     * Get the text content of the element.
     * @returns {string} The text content.
     */
    get text() {...}

    /**
     * Get the attributes of the element.
     * @returns {Object} The attributes.
     */
    get attributes() {...}

    /**
     * Query a single element from the current element.
     * @param {string} query - The query string.
     * @returns {HtmlDom} The first matching element.
     */
    querySelector(query) {...}

    /**
     * Query all matching elements from the current element.
     * @param {string} query - The query string.
     * @returns {HtmlDom[]} An array of matching elements.
     */
    querySelectorAll(query) {...}

    /**
     * Get the children of the current element.
     * @returns {HtmlDom[]} An array of child elements.
     */
    get children() {...}
}
```

### 日志

使用下列方法发送数据给dart端, 将会显示于`设置-App-Logs`, 在debug模式下同时会输出到控制台

```js
function log(level, title, content) {...}

let console = {
    log: (content) => {
        log('info', 'JS Console', content)
    },
    warn: (content) => {
        log('warning', 'JS Console', content)
    },
    error: (content) => {
        log('error', 'JS Console', content)
    },
};
```
